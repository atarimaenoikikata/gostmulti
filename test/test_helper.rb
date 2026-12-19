# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "stringio"
require "tmpdir"
require "tempfile"
require "fileutils"
require "socket"
require "timeout"
require "open3"
require "rbconfig"

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "gostmulti"

module TestHelpers
  def base_config
    {
      "version" => 1,
      "upstreams" => {
        "up" => { "type" => "socks5", "address" => "127.0.0.1:1080" }
      },
      "routes" => {
        "up" => { "domains" => ["example.com"] }
      },
      "default" => "up"
    }
  end

  def parse_config(hash, env: {})
    Gostmulti::Config.parse(YAML.dump(hash), env: env)
  end

  def normalized_config(hash, env: {})
    parse_config(hash, env: env).to_h
  end

  def assert_config_error(hash, pattern = nil, env: {})
    err = assert_raises(Gostmulti::Error) { parse_config(hash, env: env) }
    assert_match(pattern, err.message) if pattern
    err
  end

  # Builds the expected matcher rule string. GOST's HostRegexp DSL parses its
  # argument as a quoted string, so regex backslashes must be doubled.
  def expected_dsl_rule(logical_regex)
    doubled = logical_regex.gsub("\\") { "\\\\" }
    "HostRegexp(\"#{doubled}\")"
  end

  # Extracts the logical regex from a HostRegexp(...) matcher rule.
  def logical_regex_from_dsl(rule)
    inner = rule[/\AHostRegexp\("(.*)"\)\z/m, 1]
    raise "unexpected matcher rule: #{rule.inspect}" unless inner

    inner.gsub("\\\\") { "\\" }
  end

  def assert_symbol_keys(value, path = "$")
    case value
    when Hash
      value.each do |key, item|
        assert_instance_of Symbol, key, "#{path} has non-symbol key #{key.inspect}"
        assert_symbol_keys(item, "#{path}.#{key}")
      end
    when Array
      value.each_with_index { |item, index| assert_symbol_keys(item, "#{path}[#{index}]") }
    end
  end

  def assert_string_keys(value, path = "$")
    case value
    when Hash
      value.each do |key, item|
        assert_instance_of String, key, "#{path} has non-string key #{key.inspect}"
        assert_string_keys(item, "#{path}.#{key}")
      end
    when Array
      value.each_with_index { |item, index| assert_string_keys(item, "#{path}[#{index}]") }
    end
  end
end

class GostmultiTestCase < Minitest::Test
  include TestHelpers
end
