# frozen_string_literal: true

require_relative "test_helper"

class GeneratorTest < GostmultiTestCase
  def generator_for(hash)
    Gostmulti::Generator.new(normalized_config(hash))
  end

  def test_auto_service_structure_symbol_keys_and_default_node_last
    gen = generator_for(
      {
        "version" => 1,
        "listen" => { "mode" => "auto", "address" => "127.0.0.1:8080" },
        "upstreams" => {
          "up" => { "type" => "socks5", "address" => "proxy.local:1080" }
        },
        "routes" => {
          "up" => {
            "domains" => ["example.com"],
            "hosts" => ["api.example.com"]
          }
        },
        "default" => "up"
      }
    )

    out = gen.to_h
    assert_equal %i[services chains], out.keys
    assert_symbol_keys(out)

    assert_equal 1, out[:services].size
    service = out[:services].first
    assert_equal(
      {
        name: "proxy",
        addr: "127.0.0.1:8080",
        handler: { type: "auto", chain: "domain-routes" },
        listener: { type: "tcp" }
      },
      service
    )
    refute service[:handler].key?(:auth)

    assert_equal 1, out[:chains].size
    chain = out[:chains].first
    assert_equal "domain-routes", chain[:name]
    assert_equal 1, chain[:hops].size
    hop = chain[:hops].first
    assert_equal "upstreams", hop[:name]

    nodes = hop[:nodes]
    assert_equal(
      ["route-up-host-3", "route-up-domain-2", "default-up"],
      nodes.map { |node| node[:name] }
    )
    assert_equal [7, 4], nodes[0, 2].map { |node| node[:matcher][:priority] }
    assert nodes[0, 2].all? { |node| node[:matcher].is_a?(Hash) }

    default_node = nodes.last
    refute default_node.key?(:matcher)
    assert_equal "proxy.local:1080", default_node[:addr]
    assert_equal({ type: "socks5" }, default_node[:connector])
    assert_equal({ type: "tcp" }, default_node[:dialer])
  end

  def test_split_mode_services_and_auth
    gen = generator_for(
      {
        "version" => 1,
        "listen" => {
          "mode" => "split",
          "http_address" => "127.0.0.1:8081",
          "socks_address" => "127.0.0.1:1081",
          "auth" => { "username" => "user", "password" => "pass" }
        },
        "upstreams" => {
          "up" => { "type" => "http", "address" => "127.0.0.1:3128" }
        },
        "routes" => { "up" => { "hosts" => ["example.com"] } },
        "default" => "up"
      }
    )

    services = gen.to_h[:services]
    assert_equal 2, services.size
    http_service, socks_service = services

    assert_equal(
      {
        name: "http-proxy",
        addr: "127.0.0.1:8081",
        handler: {
          type: "http",
          chain: "domain-routes",
          auth: { username: "user", password: "pass" }
        },
        listener: { type: "tcp" }
      },
      http_service
    )
    assert_equal(
      {
        name: "socks-proxy",
        addr: "127.0.0.1:1081",
        handler: {
          type: "socks5",
          chain: "domain-routes",
          auth: { username: "user", password: "pass" }
        },
        listener: { type: "tcp" }
      },
      socks_service
    )
  end

  def test_auto_mode_inbound_auth
    gen = generator_for(
      base_config.merge(
        "listen" => {
          "mode" => "auto",
          "address" => ":8080",
          "auth" => { "username" => "u", "password" => "p" }
        }
      )
    )
    service = gen.to_h[:services].first
    assert_equal(
      {
        type: "auto",
        chain: "domain-routes",
        auth: { username: "u", password: "p" }
      },
      service[:handler]
    )
    refute service.key?(:auth)
    refute service[:listener].key?(:auth)
  end

  def test_all_upstream_and_virtual_node_builders
    upstreams = {
      "s5auth" => {
        "type" => "socks5",
        "address" => "s5.local:1080",
        "username" => "u1",
        "password" => "p1"
      },
      "s5plain" => { "type" => "socks5", "address" => "s5plain.local:1080" },
      "s4" => { "type" => "socks4", "address" => "s4.local:1080" },
      "httpu" => {
        "type" => "http",
        "address" => "http.local:3128",
        "username" => "hu",
        "password" => "hp"
      },
      "httpsplain" => { "type" => "https", "address" => "https.local:443" },
      "httpssni" => {
        "type" => "https",
        "address" => "sni.local:443",
        "server_name" => "sni.example",
        "username" => "su",
        "password" => "sp"
      }
    }
    routes = {}
    %w[s5auth s5plain s4 httpu httpsplain httpssni].each do |name|
      routes[name] = { "hosts" => ["#{name}.test"] }
    end
    routes["direct"] = { "hosts" => ["direct.test"] }
    routes["reject"] = { "hosts" => ["reject.test"] }

    gen = generator_for(
      {
        "version" => 1,
        "upstreams" => upstreams,
        "routes" => routes,
        "default" => "direct"
      }
    )
    nodes = gen.to_h[:chains].first[:hops].first[:nodes]
    by_name = nodes.to_h { |node| [node[:name], node] }

    assert_equal 9, nodes.size
    assert_equal "default-direct", nodes.last[:name]
    refute nodes.last.key?(:matcher)

    s5auth = by_name.fetch("route-s5auth-host-2")
    assert_equal "s5.local:1080", s5auth[:addr]
    assert_equal(
      { type: "socks5", auth: { username: "u1", password: "p1" } },
      s5auth[:connector]
    )
    assert_equal({ type: "tcp" }, s5auth[:dialer])
    assert_equal expected_dsl_rule("^(?:s5auth\\.test)\\.?$"), s5auth[:matcher][:rule]
    assert_equal 5, s5auth[:matcher][:priority]

    s5plain = by_name.fetch("route-s5plain-host-2")
    assert_equal({ type: "socks5" }, s5plain[:connector])
    refute s5plain[:connector].key?(:auth)
    assert_equal({ type: "tcp" }, s5plain[:dialer])

    s4 = by_name.fetch("route-s4-host-2")
    assert_equal "s4.local:1080", s4[:addr]
    assert_equal({ type: "socks4" }, s4[:connector])
    assert_equal({ type: "tcp" }, s4[:dialer])

    httpu = by_name.fetch("route-httpu-host-2")
    assert_equal "http.local:3128", httpu[:addr]
    assert_equal(
      { type: "http", auth: { username: "hu", password: "hp" } },
      httpu[:connector]
    )
    assert_equal({ type: "tcp" }, httpu[:dialer])

    httpsplain = by_name.fetch("route-httpsplain-host-2")
    assert_equal "https.local:443", httpsplain[:addr]
    assert_equal({ type: "http" }, httpsplain[:connector])
    assert_equal({ type: "tls", tls: { secure: true } }, httpsplain[:dialer])
    refute httpsplain[:dialer][:tls].key?(:serverName)

    httpssni = by_name.fetch("route-httpssni-host-2")
    assert_equal "sni.local:443", httpssni[:addr]
    assert_equal(
      { type: "http", auth: { username: "su", password: "sp" } },
      httpssni[:connector]
    )
    assert_equal(
      { type: "tls", tls: { secure: true, serverName: "sni.example" } },
      httpssni[:dialer]
    )

    direct = by_name.fetch("route-direct-host-2")
    refute direct.key?(:addr)
    assert_equal({ type: "virtual" }, direct[:connector])
    assert_equal({ type: "virtual" }, direct[:dialer])

    reject = by_name.fetch("route-reject-host-2")
    refute reject.key?(:addr)
    assert_equal(
      { type: "virtual", metadata: { action: "reject" } },
      reject[:connector]
    )
    assert_equal({ type: "virtual" }, reject[:dialer])
  end

  def test_default_reject_node
    nodes = generator_for(
      { "version" => 1, "upstreams" => {}, "routes" => {}, "default" => "reject" }
    ).to_h[:chains].first[:hops].first[:nodes]

    assert_equal 1, nodes.size
    node = nodes.first
    assert_equal "default-reject", node[:name]
    refute node.key?(:matcher)
    refute node.key?(:addr)
    assert_equal(
      { type: "virtual", metadata: { action: "reject" } },
      node[:connector]
    )
    assert_equal({ type: "virtual" }, node[:dialer])
  end

  def test_to_yaml_header_string_keys_and_round_trip
    gen = generator_for(base_config)
    yaml = gen.to_yaml

    assert yaml.start_with?("# Generated by gostmulti. Do not edit.\n")
    assert_equal "# Generated by gostmulti. Do not edit.", yaml.lines.first.chomp

    parsed = Psych.safe_load(yaml, aliases: false)
    assert_instance_of Hash, parsed
    assert_string_keys(parsed)
    assert_equal "proxy", parsed["services"].first["name"]
    assert_equal "auto", parsed["services"].first["handler"]["type"]
    assert_equal "domain-routes", parsed["chains"].first["name"]
    nodes = parsed["chains"].first["hops"].first["nodes"]
    assert_equal ["route-up-domain-2", "default-up"], nodes.map { |node| node["name"] }
    assert nodes.first["matcher"]["rule"].start_with?('HostRegexp("')
    refute nodes.last.key?("matcher")
  end

  def test_yaml_matcher_rules_round_trip_on_single_lines
    gen = generator_for(
      {
        "version" => 1,
        "upstreams" => {
          "up" => { "type" => "socks5", "address" => "127.0.0.1:1080" }
        },
        "routes" => {
          "up" => {
            "domains" => ["beta.example.com", "alpha.example.com"],
            "hosts" => ["api.example.com"]
          }
        },
        "default" => "up"
      }
    )
    yaml = gen.to_yaml
    parsed = Psych.safe_load(yaml, aliases: false)
    nodes = parsed["chains"].first["hops"].first["nodes"].to_h { |node| [node["name"], node] }

    domain_rule = expected_dsl_rule(
      "^(?:[^.]+\\.)*(?:alpha\\.example\\.com|beta\\.example\\.com)\\.?$"
    )
    host_rule = expected_dsl_rule("^(?:api\\.example\\.com)\\.?$")

    assert_equal domain_rule, nodes.fetch("route-up-domain-3")["matcher"]["rule"]
    assert_equal host_rule, nodes.fetch("route-up-host-3")["matcher"]["rule"]

    rule_lines = yaml.lines.grep(/HostRegexp/)
    assert_equal 2, rule_lines.size
    [domain_rule, host_rule].each do |rule|
      assert yaml.lines.any? { |line| line.include?(rule) },
             "expected matcher rule to stay on one YAML line: #{rule.inspect}"
    end
  end

  def test_no_yaml_anchors_or_aliases_with_repeated_structures
    gen = generator_for(
      {
        "version" => 1,
        "listen" => {
          "mode" => "split",
          "http_address" => "127.0.0.1:8081",
          "socks_address" => "127.0.0.1:1081",
          "auth" => { "username" => "user", "password" => "pass" }
        },
        "upstreams" => {
          "a" => {
            "type" => "http",
            "address" => "127.0.0.1:3128",
            "username" => "u",
            "password" => "p"
          },
          "b" => {
            "type" => "http",
            "address" => "127.0.0.1:3129",
            "username" => "u",
            "password" => "p"
          }
        },
        "routes" => {
          "a" => { "domains" => ["a.example.com"], "hosts" => ["api.a.example.com"] },
          "b" => { "domains" => ["b.example.com"], "hosts" => ["api.b.example.com"] }
        },
        "default" => "a"
      }
    )
    yaml = gen.to_yaml

    refute_match(/[&*]\d+\b/, yaml)
    refute_match(/^\s*[&*]\S/, yaml)
    # aliases: false would reject anchors/aliases in the emitted YAML.
    parsed = Psych.safe_load(yaml, aliases: false)
    assert_string_keys(parsed)
    assert_equal 2, parsed["services"].size
  end

  def test_large_rule_set_generates_compact_single_line_chunked_config
    domains = (0...600).map { |index| format("d%03d.test", index) }
    gen = generator_for(
      {
        "version" => 1,
        "upstreams" => {
          "up" => { "type" => "http", "address" => "127.0.0.1:3128" }
        },
        "routes" => { "up" => { "domains" => domains } },
        "default" => "up"
      }
    )
    yaml = gen.to_yaml
    parsed = Psych.safe_load(yaml, aliases: false)
    nodes = parsed["chains"].first["hops"].first["nodes"]

    assert_equal 4, nodes.size
    assert_equal(
      %w[route-up-domain-2 route-up-domain-2-p2 route-up-domain-2-p3 default-up],
      nodes.map { |node| node["name"] }
    )

    rule_lines = yaml.lines.grep(/HostRegexp/)
    assert_equal 3, rule_lines.size
    nodes.first(3).each do |node|
      rule = node["matcher"]["rule"]
      logical = logical_regex_from_dsl(rule)
      assert logical.start_with?("^(?:[^.]+\\.)*(?:"), "unexpected rule prefix: #{rule[0, 40].inspect}"
      assert logical.end_with?("\\.?$"), "unexpected rule suffix: #{rule[-20..].inspect}"
      assert_equal 4, node["matcher"]["priority"]
      assert yaml.lines.any? { |line| line.include?(rule) },
             "expected large matcher rule to stay on one YAML line"
    end
    assert_includes nodes[0]["matcher"]["rule"], "d000"
    assert_includes nodes[0]["matcher"]["rule"], "d255"
    refute_includes nodes[0]["matcher"]["rule"], "d256"
    assert_includes nodes[2]["matcher"]["rule"], "d599"
    assert_operator yaml.bytesize, :<, 200_000
  end

  def test_generator_errors_for_missing_or_invalid_listen
    err = assert_raises(Gostmulti::Error) do
      Gostmulti::Generator.new(
        { routes: {}, upstreams: {}, default: "direct" }
      ).to_h
    end
    assert_match(/listen configuration is required/, err.message)

    err = assert_raises(Gostmulti::Error) do
      Gostmulti::Generator.new(
        {
          listen: { mode: "weird", address: ":8080" },
          routes: {},
          upstreams: {},
          default: "direct"
        }
      ).to_h
    end
    assert_match(/invalid listen mode: "weird"/, err.message)
  end
end
