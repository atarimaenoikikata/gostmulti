# frozen_string_literal: true

require_relative "test_helper"
require "socket"
require "timeout"
require "tmpdir"
require "fileutils"

module IntegrationSocketHelpers
  module_function

  def monotonic
    Process.clock_gettime(Process::CLOCK_MONOTONIC)
  end

  def read_exact(io, length, timeout: 5)
    buffer = +"".b
    deadline = monotonic + timeout
    while buffer.bytesize < length
      remaining = deadline - monotonic
      if remaining <= 0
        raise Timeout::Error, "timed out reading #{length} bytes (got #{buffer.bytesize})"
      end

      ready = IO.select([io], nil, nil, remaining)
      raise Timeout::Error, "timed out reading #{length} bytes (got #{buffer.bytesize})" unless ready

      chunk = io.read_nonblock(length - buffer.bytesize, exception: false)
      case chunk
      when :wait_readable
        next
      when nil
        raise EOFError, "unexpected EOF after #{buffer.bytesize} of #{length} bytes"
      else
        buffer << chunk.b
      end
    end
    buffer
  end

  def read_until(io, delimiter, timeout: 5, max_bytes: 65_536)
    marker = delimiter.b
    buffer = +"".b
    deadline = monotonic + timeout
    until buffer.include?(marker)
      remaining = deadline - monotonic
      raise Timeout::Error, "timed out waiting for #{delimiter.inspect}" if remaining <= 0

      ready = IO.select([io], nil, nil, remaining)
      raise Timeout::Error, "timed out waiting for #{delimiter.inspect}" unless ready

      chunk = io.read_nonblock(4096, exception: false)
      case chunk
      when :wait_readable
        next
      when nil
        raise EOFError, "unexpected EOF waiting for #{delimiter.inspect} (got #{buffer.inspect})"
      else
        buffer << chunk.b
      end
      raise "response exceeded #{max_bytes} bytes" if buffer.bytesize > max_bytes
    end
    buffer
  end

  def read_all(io, timeout: 5, max_bytes: 1_048_576)
    buffer = +"".b
    deadline = monotonic + timeout
    loop do
      remaining = deadline - monotonic
      break if remaining <= 0

      ready = IO.select([io], nil, nil, remaining)
      break unless ready

      chunk = io.read_nonblock(4096, exception: false)
      case chunk
      when :wait_readable
        next
      when nil
        break
      else
        buffer << chunk.b
        raise "response exceeded #{max_bytes} bytes" if buffer.bytesize > max_bytes
      end
    end
    buffer
  end
end

# Minimal local HTTP proxy upstream. GOST's HTTP connector sends a CONNECT
# request and then the tunneled HTTP request; we answer with a marker body.
class FakeUpstream
  attr_reader :port, :marker

  def initialize(marker)
    @marker = marker
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @threads = []
    @mutex = Mutex.new
    @accept_thread = Thread.new { accept_loop }
  end

  def address
    "127.0.0.1:#{@port}"
  end

  def close
    begin
      @server.close unless @server.closed?
    rescue IOError
      nil
    end
    @accept_thread&.join(1)
    @accept_thread&.kill
    threads = @mutex.synchronize { @threads.dup }
    threads.each do |thread|
      thread.kill if thread.alive?
      thread.join(1)
    end
  end

  private

  def accept_loop
    loop do
      socket = begin
        @server.accept
      rescue IOError, Errno::EBADF, Errno::EINVAL
        break
      end
      thread = Thread.new(socket) { |client| handle_client(client) }
      @mutex.synchronize { @threads << thread }
    end
  end

  def handle_client(socket)
    first = IntegrationSocketHelpers.read_until(socket, "\r\n\r\n", timeout: 3)
    if first.start_with?("CONNECT ")
      socket.write("HTTP/1.1 200 Connection Established\r\n\r\n")
      IntegrationSocketHelpers.read_until(socket, "\r\n\r\n", timeout: 3)
    end

    body = @marker
    response = "HTTP/1.1 200 OK\r\n" \
               "Content-Type: text/plain\r\n" \
               "Content-Length: #{body.bytesize}\r\n" \
               "Connection: close\r\n" \
               "\r\n" \
               "#{body}"
    socket.write(response)
    socket.flush
  rescue StandardError
    nil
  ensure
    begin
      socket.close unless socket.closed?
    rescue IOError
      nil
    end
  end
end

class IntegrationTest < GostmultiTestCase
  def setup
    @gost = resolve_gost
    skip "gost binary not available; set GOST_BIN or install gost" unless @gost
    @upstreams = []
    @gost_pids = []
    @tmpdirs = []
  end

  def teardown
    @gost_pids.dup.each { |pid| stop_gost(pid) }
    @gost_pids.clear
    @upstreams.each do |upstream|
      upstream.close
    rescue StandardError
      nil
    end
    @upstreams.clear
    @tmpdirs.each do |dir|
      FileUtils.remove_entry(dir)
    rescue StandardError
      nil
    end
    @tmpdirs.clear
  end

  def resolve_gost
    configured = ENV["GOST_BIN"] || "gost"
    candidates =
      if configured.include?(File::SEPARATOR)
        [configured]
      else
        ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).map do |dir|
          File.join(dir, configured)
        end
      end
    candidates.find { |path| File.executable?(path) }
  end

  def start_upstream(marker)
    upstream = FakeUpstream.new(marker)
    @upstreams << upstream
    upstream
  end

  def free_port
    server = TCPServer.new("127.0.0.1", 0)
    port = server.addr[1]
    server.close
    port
  end

  def start_gost(config_hash)
    dir = Dir.mktmpdir("gostmulti-integration")
    @tmpdirs << dir
    config = Gostmulti::Config.parse(YAML.dump(config_hash), env: {})
    yaml = Gostmulti::Generator.new(config.to_h).to_yaml
    config_path = File.join(dir, "gost.yaml")
    File.write(config_path, yaml)
    log_path = File.join(dir, "gost.log")
    pid = nil
    File.open(log_path, "w") do |log|
      pid = Process.spawn(@gost, "-C", config_path, out: log, err: log, pgroup: true)
    end
    @gost_pids << pid
    { pid: pid, dir: dir, config_path: config_path, log_path: log_path }
  end

  def wait_for_port(port, gost_info, timeout: 10)
    deadline = IntegrationSocketHelpers.monotonic + timeout
    loop do
      begin
        socket = TCPSocket.new("127.0.0.1", port)
        socket.close
        return
      rescue Errno::ECONNREFUSED, Errno::EADDRNOTAVAIL, Errno::ECONNRESET
        # Keep polling until the listener is ready.
      end

      reaped = Process.waitpid(gost_info[:pid], Process::WNOHANG)
      if reaped
        @gost_pids.delete(gost_info[:pid])
        log = File.exist?(gost_info[:log_path]) ? File.read(gost_info[:log_path]) : ""
        flunk "gost exited before listening on 127.0.0.1:#{port}:\n#{log}"
      end

      remaining = deadline - IntegrationSocketHelpers.monotonic
      if remaining <= 0
        log = File.exist?(gost_info[:log_path]) ? File.read(gost_info[:log_path]) : ""
        flunk "gost did not listen on 127.0.0.1:#{port} within #{timeout}s:\n#{log}"
      end
      sleep [0.02, remaining].min
    end
  end

  def stop_gost(pid)
    begin
      Process.kill("TERM", -pid)
    rescue Errno::ESRCH, Errno::EPERM
      begin
        Process.kill("TERM", pid)
      rescue Errno::ESRCH
        nil
      end
    end

    deadline = IntegrationSocketHelpers.monotonic + 3
    loop do
      begin
        return if Process.waitpid(pid, Process::WNOHANG)
      rescue Errno::ECHILD
        return
      end

      if IntegrationSocketHelpers.monotonic >= deadline
        begin
          Process.kill("KILL", -pid)
        rescue Errno::ESRCH, Errno::EPERM
          begin
            Process.kill("KILL", pid)
          rescue Errno::ESRCH
            nil
          end
        end
        begin
          Process.waitpid(pid)
        rescue Errno::ECHILD
          nil
        end
        return
      end
      sleep 0.02
    end
  end

  def parse_http_status(response)
    response.to_s.lines.first.to_s[/\AHTTP\/\d(?:\.\d)?\s+(\d{3})/, 1]&.to_i
  end

  def http_connect_get(port, host, target_port: 80, path: "/", timeout: 5)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write(
      "CONNECT #{host}:#{target_port} HTTP/1.1\r\n" \
      "Host: #{host}:#{target_port}\r\n" \
      "\r\n"
    )
    connect_response = IntegrationSocketHelpers.read_until(socket, "\r\n\r\n", timeout: timeout)
    connect_status = parse_http_status(connect_response)
    unless connect_status == 200
      return { connect_status: connect_status, status: nil, body: connect_response }
    end

    socket.write(
      "GET #{path} HTTP/1.1\r\n" \
      "Host: #{host}\r\n" \
      "Connection: close\r\n" \
      "\r\n"
    )
    data = IntegrationSocketHelpers.read_all(socket, timeout: timeout)
    { connect_status: connect_status, status: parse_http_status(data), body: data }
  ensure
    begin
      socket&.close
    rescue IOError
      nil
    end
  end

  def http_absolute_get(port, host, path: "/", timeout: 5)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write(
      "GET http://#{host}#{path} HTTP/1.1\r\n" \
      "Host: #{host}\r\n" \
      "Connection: close\r\n" \
      "\r\n"
    )
    data = IntegrationSocketHelpers.read_all(socket, timeout: timeout)
    { status: parse_http_status(data), body: data }
  ensure
    begin
      socket&.close
    rescue IOError
      nil
    end
  end

  def consume_socks5_bound_address(socket, address_type, timeout:)
    case address_type
    when 1
      IntegrationSocketHelpers.read_exact(socket, 4 + 2, timeout: timeout)
    when 3
      length = IntegrationSocketHelpers.read_exact(socket, 1, timeout: timeout).unpack1("C")
      IntegrationSocketHelpers.read_exact(socket, length + 2, timeout: timeout)
    when 4
      IntegrationSocketHelpers.read_exact(socket, 16 + 2, timeout: timeout)
    else
      raise "unexpected SOCKS5 address type: #{address_type}"
    end
  end

  def socks5_http_get(port, host, target_port: 80, path: "/", timeout: 5)
    socket = TCPSocket.new("127.0.0.1", port)
    socket.write("\x05\x01\x00".b)
    greeting = IntegrationSocketHelpers.read_exact(socket, 2, timeout: timeout)
    unless greeting == "\x05\x00".b
      raise "unexpected SOCKS5 greeting: #{greeting.inspect}"
    end

    request = +"\x05\x01\x00\x03".b
    request << [host.bytesize].pack("C")
    request << host.b
    request << [target_port].pack("n")
    socket.write(request)

    header = IntegrationSocketHelpers.read_exact(socket, 4, timeout: timeout)
    version, reply, reserved, address_type = header.unpack("C4")
    unless version == 5 && reserved == 0
      raise "unexpected SOCKS5 reply header: #{header.inspect}"
    end
    consume_socks5_bound_address(socket, address_type, timeout: timeout)
    return { reply: reply, status: nil, body: nil } unless reply == 0

    socket.write(
      "GET #{path} HTTP/1.1\r\n" \
      "Host: #{host}\r\n" \
      "Connection: close\r\n" \
      "\r\n"
    )
    data = IntegrationSocketHelpers.read_all(socket, timeout: timeout)
    { reply: reply, status: parse_http_status(data), body: data }
  ensure
    begin
      socket&.close
    rescue IOError
      nil
    end
  end

  def assert_http_marker(port, host, marker, via: :http)
    result =
      if via == :socks
        socks5_http_get(port, host)
      else
        http_connect_get(port, host)
      end
    if via == :socks
      assert_equal 0, result[:reply], "expected SOCKS5 success for #{host}: #{result.inspect}"
    end
    assert_equal 200, result[:status], "expected HTTP 200 for #{host}: #{result.inspect}"
    assert_includes result[:body].to_s, marker, "expected marker #{marker} for #{host}: #{result.inspect}"
    result
  end

  def routing_routes
    {
      "a" => {
        "domains" => ["example.test"],
        "hosts" => ["exact.sub.example.test"]
      },
      "b" => {
        "domains" => ["sub.example.test"]
      }
    }
  end

  def routing_config(listen:, upstreams:, default: "fallback")
    {
      "version" => 1,
      "listen" => listen,
      "upstreams" => upstreams.each_with_object({}) do |(name, upstream), out|
        out[name.to_s] = { "type" => "http", "address" => upstream.address }
      end,
      "routes" => routing_routes,
      "default" => default
    }
  end

  def test_http_proxy_routing_matrix_with_auto_mode
    a = start_upstream("MARKER_UPSTREAM_A")
    b = start_upstream("MARKER_UPSTREAM_B")
    fallback = start_upstream("MARKER_FALLBACK")
    port = free_port
    info = start_gost(
      routing_config(
        listen: { "mode" => "auto", "address" => "127.0.0.1:#{port}" },
        upstreams: { a: a, b: b, fallback: fallback }
      )
    )
    wait_for_port(port, info)

    assert_http_marker(port, "example.test", a.marker)
    assert_http_marker(port, "foo.example.test", a.marker)
    assert_http_marker(port, "sub.example.test", b.marker)
    assert_http_marker(port, "deep.sub.example.test", b.marker)
    assert_http_marker(port, "exact.sub.example.test", a.marker)
    assert_http_marker(port, "EXACT.SUB.EXAMPLE.TEST", a.marker)
    assert_http_marker(port, "exact.sub.example.test.", a.marker)
    assert_http_marker(port, "notexample.test", fallback.marker)
    assert_http_marker(port, "unmatched.test", fallback.marker)

    result = http_absolute_get(port, "sub.example.test")
    assert_equal 200, result[:status], "expected absolute-URI HTTP GET to succeed: #{result.inspect}"
    assert_includes result[:body].to_s, b.marker
  end

  def test_socks5_domain_routing_and_split_mode
    a = start_upstream("SOCKS_MARKER_A")
    b = start_upstream("SOCKS_MARKER_B")
    fallback = start_upstream("SOCKS_MARKER_DEFAULT")
    http_port = free_port
    socks_port = free_port
    info = start_gost(
      routing_config(
        listen: {
          "mode" => "split",
          "http_address" => "127.0.0.1:#{http_port}",
          "socks_address" => "127.0.0.1:#{socks_port}"
        },
        upstreams: { a: a, b: b, fallback: fallback }
      )
    )
    wait_for_port(http_port, info)
    wait_for_port(socks_port, info)

    assert_http_marker(socks_port, "example.test", a.marker, via: :socks)
    assert_http_marker(socks_port, "foo.example.test", a.marker, via: :socks)
    assert_http_marker(socks_port, "sub.example.test", b.marker, via: :socks)
    assert_http_marker(socks_port, "deep.sub.example.test", b.marker, via: :socks)
    assert_http_marker(socks_port, "exact.sub.example.test", a.marker, via: :socks)
    assert_http_marker(socks_port, "EXACT.SUB.EXAMPLE.TEST", a.marker, via: :socks)
    assert_http_marker(socks_port, "exact.sub.example.test.", a.marker, via: :socks)
    assert_http_marker(socks_port, "notexample.test", fallback.marker, via: :socks)
    assert_http_marker(socks_port, "unmatched.test", fallback.marker, via: :socks)

    assert_http_marker(http_port, "sub.example.test", b.marker)
  end

  def test_reject_default_fails_closed_while_matching_rule_succeeds
    a = start_upstream("REJECT_TEST_MARKER")
    port = free_port
    info = start_gost(
      {
        "version" => 1,
        "listen" => { "mode" => "auto", "address" => "127.0.0.1:#{port}" },
        "upstreams" => {
          "a" => { "type" => "http", "address" => a.address }
        },
        "routes" => { "a" => { "domains" => ["allowed.test"] } },
        "default" => "reject"
      }
    )
    wait_for_port(port, info)

    assert_http_marker(port, "allowed.test", a.marker)
    assert_http_marker(port, "sub.allowed.test", a.marker)
    assert_http_marker(port, "allowed.test", a.marker, via: :socks)

    http_result = begin
      http_connect_get(port, "unmatched.test")
    rescue StandardError => e
      { error: e }
    end
    http_failed =
      http_result[:error] ||
      http_result[:connect_status] != 200 ||
      http_result[:status] != 200
    assert http_failed, "expected unmatched HTTP request to fail closed: #{http_result.inspect}"
    refute_includes http_result[:body].to_s, a.marker

    socks_result = begin
      socks5_http_get(port, "unmatched.test")
    rescue StandardError => e
      { error: e }
    end
    socks_failed =
      socks_result[:error] ||
      socks_result[:reply] != 0 ||
      socks_result[:status] != 200
    assert socks_failed, "expected unmatched SOCKS5 request to fail closed: #{socks_result.inspect}"
    refute_includes socks_result[:body].to_s, a.marker
  end
end
