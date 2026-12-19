# frozen_string_literal: true

require_relative "test_helper"

class ConfigTest < GostmultiTestCase
  def test_version_and_error_class
    assert_equal "0.1.0", Gostmulti::VERSION
    assert_operator Gostmulti::Error, :<, StandardError
  end

  def test_minimal_config_defaults
    config = parse_config({ "version" => 1, "upstreams" => {}, "default" => "direct" })

    assert_equal(
      {
        listen: {
          mode: "auto",
          address: ":8080",
          http_address: nil,
          socks_address: nil,
          auth: nil
        },
        upstreams: {},
        routes: {},
        default: "direct"
      },
      config.to_h
    )
  end

  def test_full_auto_config_normalizes
    config = parse_config(
      {
        "version" => 1,
        "listen" => {
          "mode" => "auto",
          "address" => "127.0.0.1:8080",
          "auth" => { "username" => "user", "password" => "pass" }
        },
        "upstreams" => {
          "s5" => {
            "type" => "socks",
            "address" => "proxy.local:1080",
            "username" => "u",
            "password" => "p"
          },
          "h" => {
            "type" => "https",
            "address" => "secure.local:443",
            "server_name" => "sni.local"
          }
        },
        "routes" => {
          "s5" => {
            "domains" => ["Example.COM.", "sub.example.com"],
            "hosts" => ["API.Example.COM."]
          },
          "reject" => { "domains" => ["ads.example.net"] }
        },
        "default" => "h"
      }
    )

    assert_equal(
      {
        listen: {
          mode: "auto",
          address: "127.0.0.1:8080",
          http_address: nil,
          socks_address: nil,
          auth: { username: "user", password: "pass" }
        },
        upstreams: {
          "s5" => {
            type: "socks5",
            address: "proxy.local:1080",
            username: "u",
            password: "p",
            server_name: nil
          },
          "h" => {
            type: "https",
            address: "secure.local:443",
            username: nil,
            password: nil,
            server_name: "sni.local"
          }
        },
        routes: {
          "s5" => {
            domains: ["example.com", "sub.example.com"],
            hosts: ["api.example.com"]
          },
          "reject" => {
            domains: ["ads.example.net"],
            hosts: []
          }
        },
        default: "h"
      },
      config.to_h
    )
  end

  def test_split_listen_defaults_and_explicit_addresses
    default_split = parse_config(
      {
        "version" => 1,
        "listen" => { "mode" => "split" },
        "upstreams" => {},
        "default" => "reject"
      }
    )
    assert_equal(
      {
        mode: "split",
        address: nil,
        http_address: ":8080",
        socks_address: ":1080",
        auth: nil
      },
      default_split.to_h[:listen]
    )

    explicit_split = parse_config(
      {
        "version" => 1,
        "listen" => {
          "mode" => "split",
          "http_address" => "127.0.0.1:8081",
          "socks_address" => "127.0.0.1:1081",
          "auth" => { "username" => "u", "password" => "p" }
        },
        "upstreams" => {},
        "default" => "direct"
      }
    )
    assert_equal(
      {
        mode: "split",
        address: nil,
        http_address: "127.0.0.1:8081",
        socks_address: "127.0.0.1:1081",
        auth: { username: "u", password: "p" }
      },
      explicit_split.to_h[:listen]
    )
  end

  def test_listen_mode_defaults_to_auto_when_omitted
    config = parse_config(
      base_config.merge("listen" => { "address" => "127.0.0.1:9000" })
    )
    assert_equal "auto", config.to_h[:listen][:mode]
    assert_equal "127.0.0.1:9000", config.to_h[:listen][:address]
  end

  def test_to_h_returns_a_deep_copy
    config = parse_config(base_config)
    copy = config.to_h

    copy[:listen][:mode] = "split"
    copy[:upstreams]["up"][:type] = "http"
    copy[:routes]["up"][:domains] << "mutated.test"

    fresh = config.to_h
    assert_equal "auto", fresh[:listen][:mode]
    assert_equal "socks5", fresh[:upstreams]["up"][:type]
    assert_equal ["example.com"], fresh[:routes]["up"][:domains]
  end

  def test_load_file_reads_and_expands_env
    Dir.mktmpdir do |dir|
      path = File.join(dir, "routes.yml")
      File.write(
        path,
        <<~YAML
          version: 1
          listen:
            auth:
              username: user
              password: ${SECRET}
          upstreams:
            up:
              type: socks5
              address: 127.0.0.1:1080
          routes:
            up:
              domains: [example.com]
          default: up
        YAML
      )

      config = Gostmulti::Config.load_file(path, env: { "SECRET" => "s3cret" })
      assert_equal "s3cret", config.to_h[:listen][:auth][:password]
    end
  end

  def test_load_file_missing_file_raises_error
    Dir.mktmpdir do |dir|
      path = File.join(dir, "missing.yml")
      err = assert_raises(Gostmulti::Error) do
        Gostmulti::Config.load_file(path, env: {})
      end
      assert_match(/cannot read #{Regexp.escape(path)}/, err.message)
    end
  end

  def test_parse_non_string_raises_error
    err = assert_raises(Gostmulti::Error) { Gostmulti::Config.parse(123, env: {}) }
    assert_match(/configuration must be a string/, err.message)
  end

  def test_parse_invalid_yaml_raises_error
    err = assert_raises(Gostmulti::Error) do
      Gostmulti::Config.parse("version: [\n", env: {})
    end
    assert_match(/invalid YAML/, err.message)
  end

  def test_parse_non_mapping_raises_error
    err = assert_raises(Gostmulti::Error) do
      Gostmulti::Config.parse("- a\n- b\n", env: {})
    end
    assert_match(/configuration must be a mapping/, err.message)
  end

  def test_unknown_top_level_key_is_rejected
    assert_config_error(
      base_config.merge("bogus" => true),
      /unknown key "bogus" in configuration/
    )
  end

  def test_version_is_required_and_must_be_integer_one
    missing = base_config.reject { |key, _| key == "version" }
    assert_config_error(missing, /version is required/)

    [nil, 2, 0, "1", 1.0, true].each do |bad|
      assert_config_error(
        base_config.merge("version" => bad),
        /version must be integer 1/,
        env: {}
      )
    end
  end

  def test_upstreams_is_required_and_must_be_a_mapping
    missing = base_config.reject { |key, _| key == "upstreams" }
    assert_config_error(missing, /upstreams is required/)

    assert_config_error(base_config.merge("upstreams" => "nope"), /upstreams must be a mapping/)
    assert_config_error(base_config.merge("upstreams" => []), /upstreams must be a mapping/)

    empty = parse_config(
      { "version" => 1, "upstreams" => {}, "default" => "reject" }
    )
    assert_equal({}, empty.to_h[:upstreams])
  end

  def test_default_is_required_and_must_be_defined
    missing = base_config.reject { |key, _| key == "default" }
    assert_config_error(missing, /default is required/)

    assert_config_error(base_config.merge("default" => 1), /default must be a string/)
    assert_config_error(
      base_config.merge("default" => "missing"),
      /default "missing" must be a defined upstream, "direct", or "reject"/
    )

    assert_equal "direct", parse_config(base_config.merge("default" => "direct")).to_h[:default]
    assert_equal "reject", parse_config(base_config.merge("default" => "reject")).to_h[:default]
  end

  def test_multiple_validation_errors_are_joined
    err = assert_config_error(
      base_config.merge("bogus" => 1, "version" => 2),
      /unknown key "bogus" in configuration.*; .*version must be integer 1/
    )
    assert_match(/version must be integer 1/, err.message)
  end

  def test_listen_must_be_a_mapping_and_rejects_unknown_keys
    assert_config_error(base_config.merge("listen" => "x"), /listen must be a mapping/)
    assert_config_error(
      base_config.merge("listen" => { "bogus" => 1 }),
      /unknown key "bogus" in listen/
    )
  end

  def test_listen_mode_validation
    ["both", "AUTO", "", 1, nil].each do |bad_mode|
      assert_config_error(
        base_config.merge("listen" => { "mode" => bad_mode }),
        /listen\.mode must be "auto" or "split"/
      )
    end
  end

  def test_listen_mode_address_exclusivity
    assert_config_error(
      base_config.merge(
        "listen" => { "mode" => "auto", "http_address" => ":8081" }
      ),
      /listen\.http_address is not allowed in auto mode/
    )
    assert_config_error(
      base_config.merge(
        "listen" => { "mode" => "auto", "socks_address" => ":1081" }
      ),
      /listen\.socks_address is not allowed in auto mode/
    )
    assert_config_error(
      base_config.merge(
        "listen" => { "mode" => "split", "address" => ":8080" }
      ),
      /listen\.address is not allowed in split mode/
    )
  end

  def test_listen_address_validation
    valid = [
      ":8080",
      "0.0.0.0:8080",
      "127.0.0.1:1",
      "localhost:65535",
      "[::1]:8080",
      "[2001:db8::1]:443"
    ]
    valid.each do |addr|
      config = parse_config(base_config.merge("listen" => { "address" => addr }))
      assert_equal addr, config.to_h[:listen][:address], "expected #{addr.inspect} to be valid"
    end

    invalid = [
      "",
      8080,
      "localhost",
      "localhost:",
      ":0",
      ":65536",
      ":abc",
      "http://localhost:80",
      "user@localhost:80",
      "local host:80",
      "host/path:80",
      "256.256.256.256:80",
      "[not-ipv6]:80",
      "[127.0.0.1]:80",
      "::1:8080",
      "-bad.example:80",
      "bad-.example:80"
    ]
    invalid.each do |addr|
      assert_config_error(
        base_config.merge("listen" => { "address" => addr }),
        /listen\.address/,
        env: {}
      )
    end
  end

  def test_listen_auth_validation
    assert_config_error(
      base_config.merge("listen" => { "auth" => "user:pass" }),
      /listen\.auth must be a mapping/
    )
    assert_config_error(
      base_config.merge(
        "listen" => { "auth" => { "username" => "u", "password" => "p", "extra" => "x" } }
      ),
      /unknown key "extra" in listen\.auth/
    )
    assert_config_error(
      base_config.merge("listen" => { "auth" => { "username" => "u" } }),
      /listen\.auth\.password is required/
    )
    assert_config_error(
      base_config.merge("listen" => { "auth" => { "password" => "p" } }),
      /listen\.auth\.username is required/
    )
    assert_config_error(
      base_config.merge("listen" => { "auth" => { "username" => "", "password" => "p" } }),
      /listen\.auth\.username must be a non-empty string/
    )
    assert_config_error(
      base_config.merge("listen" => { "auth" => { "username" => "u", "password" => 1 } }),
      /listen\.auth\.password must be a non-empty string/
    )
    assert_config_error(
      base_config.merge("listen" => { "auth" => nil }),
      /listen\.auth must be a mapping/
    )
  end

  def test_upstream_name_validation_and_reserved_names
    upstream = { "type" => "socks5", "address" => "127.0.0.1:1080" }

    ["-bad", "bad.name", "bad name", "bad/name", "", "bad:name"].each do |name|
      assert_config_error(
        {
          "version" => 1,
          "upstreams" => { name => upstream },
          "default" => "direct"
        },
        /upstream name .* is invalid/,
        env: {}
      )
    end

    %w[direct reject].each do |name|
      assert_config_error(
        {
          "version" => 1,
          "upstreams" => { name => upstream },
          "default" => "direct"
        },
        /upstream name "#{name}" is reserved/,
        env: {}
      )
    end

    %w[a A1 a_b-c 0abc].each do |name|
      config = parse_config(
        {
          "version" => 1,
          "upstreams" => { name => upstream },
          "default" => name
        }
      )
      assert config.to_h[:upstreams].key?(name)
    end
  end

  def test_upstream_entry_validation
    assert_config_error(
      { "version" => 1, "upstreams" => { "up" => "socks5" }, "default" => "direct" },
      /upstreams\.up must be a mapping/
    )
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => {
          "up" => { "type" => "socks5", "address" => "127.0.0.1:1080", "extra" => 1 }
        },
        "default" => "up"
      },
      /unknown key "extra" in upstreams\.up/
    )
  end

  def test_upstream_type_validation_and_aliases
    base_upstream = { "address" => "127.0.0.1:1080" }

    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => base_upstream },
        "default" => "up"
      },
      /upstreams\.up\.type is required/
    )
    ["ftp", "SOCKS5", "", 1, nil].each do |bad_type|
      assert_config_error(
        {
          "version" => 1,
          "upstreams" => { "up" => base_upstream.merge("type" => bad_type) },
          "default" => "up"
        },
        /upstreams\.up\.type must be one of: socks5, socks, socks5h, socks4, http, https/,
        env: {}
      )
    end

    {
      "socks5" => "socks5",
      "socks" => "socks5",
      "socks5h" => "socks5",
      "socks4" => "socks4",
      "http" => "http",
      "https" => "https"
    }.each do |raw_type, normalized_type|
      config = parse_config(
        {
          "version" => 1,
          "upstreams" => { "up" => base_upstream.merge("type" => raw_type) },
          "default" => "up"
        }
      )
      assert_equal normalized_type, config.to_h[:upstreams]["up"][:type]
    end
  end

  def test_upstream_address_validation
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => { "type" => "http" } },
        "default" => "up"
      },
      /upstreams\.up\.address is required/
    )
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => { "type" => "http", "address" => "not-an-address" } },
        "default" => "up"
      },
      /upstreams\.up\.address must be a valid host:port address/
    )
  end

  def test_upstream_credentials_pairing
    upstream = { "type" => "socks5", "address" => "127.0.0.1:1080" }

    config = parse_config(
      { "version" => 1, "upstreams" => { "up" => upstream }, "default" => "up" }
    )
    assert_nil config.to_h[:upstreams]["up"][:username]
    assert_nil config.to_h[:upstreams]["up"][:password]

    config = parse_config(
      {
        "version" => 1,
        "upstreams" => { "up" => upstream.merge("username" => "u", "password" => "p") },
        "default" => "up"
      }
    )
    assert_equal "u", config.to_h[:upstreams]["up"][:username]
    assert_equal "p", config.to_h[:upstreams]["up"][:password]

    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => upstream.merge("username" => "u") },
        "default" => "up"
      },
      /upstreams\.up must specify both username and password when either is present/
    )
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => upstream.merge("password" => "p") },
        "default" => "up"
      },
      /upstreams\.up must specify both username and password when either is present/
    )
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => upstream.merge("username" => "", "password" => "p") },
        "default" => "up"
      },
      /upstreams\.up\.username must be a non-empty string/
    )
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => upstream.merge("username" => "u", "password" => 1) },
        "default" => "up"
      },
      /upstreams\.up\.password must be a non-empty string/
    )
  end

  def test_upstream_server_name_only_allowed_for_https
    socks = { "type" => "socks5", "address" => "127.0.0.1:1080" }
    assert_config_error(
      {
        "version" => 1,
        "upstreams" => { "up" => socks.merge("server_name" => "sni.example") },
        "default" => "up"
      },
      /upstreams\.up\.server_name is only allowed for https upstreams/
    )

    https = { "type" => "https", "address" => "proxy.example:443" }
    [ "", 1, nil ].each do |bad|
      assert_config_error(
        {
          "version" => 1,
          "upstreams" => { "up" => https.merge("server_name" => bad) },
          "default" => "up"
        },
        /upstreams\.up\.server_name must be a non-empty string/,
        env: {}
      )
    end

    config = parse_config(
      {
        "version" => 1,
        "upstreams" => { "up" => https.merge("server_name" => "sni.example") },
        "default" => "up"
      }
    )
    assert_equal "sni.example", config.to_h[:upstreams]["up"][:server_name]

    config = parse_config(
      { "version" => 1, "upstreams" => { "up" => https }, "default" => "up" }
    )
    assert_nil config.to_h[:upstreams]["up"][:server_name]
  end

  def test_routes_may_be_absent_null_or_empty
    without_routes = base_config.reject { |key, _| key == "routes" }
    assert_equal({}, parse_config(without_routes).to_h[:routes])
    assert_equal({}, parse_config(base_config.merge("routes" => nil)).to_h[:routes])
    assert_equal({}, parse_config(base_config.merge("routes" => {})).to_h[:routes])
  end

  def test_routes_must_be_mapping_with_valid_targets_and_entries
    assert_config_error(base_config.merge("routes" => []), /routes must be a mapping/)
    assert_config_error(base_config.merge("routes" => "x"), /routes must be a mapping/)
    assert_config_error(
      base_config.merge("routes" => { "up" => "x" }),
      /routes\.up must be a mapping/
    )
    assert_config_error(
      base_config.merge(
        "routes" => { "up" => { "domains" => ["example.com"], "extra" => 1 } }
      ),
      /unknown key "extra" in routes\.up/
    )
    assert_config_error(
      base_config.merge("routes" => { "missing" => { "domains" => ["example.com"] } }),
      /routes\.missing refers to undefined target "missing"/
    )
    assert_config_error(
      base_config.merge("routes" => { "up" => { "domains" => "example.com" } }),
      /routes\.up\.domains must be a list/
    )
    assert_config_error(
      base_config.merge("routes" => { "up" => { "hosts" => "example.com" } }),
      /routes\.up\.hosts must be a list/
    )
    assert_config_error(
      base_config.merge("routes" => { "up" => { "domains" => [123] } }),
      /routes\.up\.domains\[0\] must be a string/,
      env: {}
    )
    assert_config_error(
      base_config.merge("routes" => { "up" => { "hosts" => [nil] } }),
      /routes\.up\.hosts\[0\] must be a string/,
      env: {}
    )
    assert_config_error(
      base_config.merge("routes" => { "up" => { "domains" => nil } }),
      /routes\.up\.domains must be a list/
    )
    assert_config_error(
      base_config.merge("routes" => { 123 => { "domains" => ["example.com"] } }),
      /route target 123 must be a string/,
      env: {}
    )
  end

  def test_route_entries_must_define_at_least_one_domain_or_host
    [
      {},
      { "domains" => [] },
      { "hosts" => [] },
      { "domains" => [], "hosts" => [] }
    ].each do |route|
      assert_config_error(
        base_config.merge("routes" => { "up" => route }),
        /routes\.up must define at least one domain or host/
      )
    end

    config = parse_config(
      base_config.merge("routes" => { "up" => { "domains" => [], "hosts" => ["api.example.com"] } })
    )
    assert_equal ["api.example.com"], config.to_h[:routes]["up"][:hosts]

    config = parse_config(
      base_config.merge("routes" => { "up" => { "domains" => ["example.com"], "hosts" => [] } })
    )
    assert_equal ["example.com"], config.to_h[:routes]["up"][:domains]
  end

  def test_routes_accept_reserved_targets
    config = parse_config(
      base_config.merge(
        "routes" => {
          "direct" => { "hosts" => ["local.test"] },
          "reject" => { "domains" => ["ads.test"] }
        }
      )
    )
    assert_equal ["local.test"], config.to_h[:routes]["direct"][:hosts]
    assert_equal ["ads.test"], config.to_h[:routes]["reject"][:domains]
  end

  def test_hostname_normalization_and_deduplication
    config = parse_config(
      base_config.merge(
        "routes" => {
          "up" => {
            "domains" => ["Example.COM.", "example.com", "Sub.Example.Com."],
            "hosts" => ["API.EXAMPLE.COM.", "api.example.com"]
          }
        }
      )
    )
    assert_equal ["example.com", "sub.example.com"], config.to_h[:routes]["up"][:domains]
    assert_equal ["api.example.com"], config.to_h[:routes]["up"][:hosts]
  end

  def test_valid_hostnames
    valid = [
      "example.com",
      "localhost",
      "xn--bcher-kva.example",
      "_dmarc.example.com",
      "a-b.example.com",
      "#{'a' * 63}.example.com",
      ["a" * 63, "b" * 63, "c" * 63, "d" * 61].join(".")
    ]
    valid.each do |name|
      config = parse_config(
        base_config.merge("routes" => { "up" => { "hosts" => [name] } })
      )
      assert_equal [name], config.to_h[:routes]["up"][:hosts], "expected #{name.inspect} to be valid"
    end
  end

  def test_invalid_hostnames
    too_long = [ "a" * 63, "b" * 63, "c" * 63, "d" * 62, "e" ].join(".")
    assert_operator too_long.length, :>, 253

    cases = {
      "*.example.com" => /wildcards are not allowed/,
      "foo?.example.com" => /wildcards are not allowed/,
      "192.168.0.1" => /IP addresses are not allowed/,
      "::1" => /IP addresses are not allowed/,
      "[::1]" => /IP addresses are not allowed/,
      "münchen.example" => /must be ASCII/,
      "例え.jp" => /must be ASCII/,
      ".example.com" => /leading dot is not allowed/,
      "example.com.." => /empty label/,
      "" => /hostname must not be empty/,
      "https://example.com" => /schemes and paths are not allowed/,
      "example.com/path" => /schemes and paths are not allowed/,
      "exa mple.com" => /whitespace is not allowed/,
      "example.com:443" => /ports are not allowed/,
      "a..b.example" => /empty label/,
      "-a.example.com" => /must not start or end with a hyphen/,
      "a-.example.com" => /must not start or end with a hyphen/,
      "a!b.example.com" => /invalid characters/,
      "#{'a' * 64}.example.com" => /label is too long/,
      too_long => /hostname is too long/
    }

    cases.each do |name, pattern|
      assert_config_error(
        base_config.merge("routes" => { "up" => { "hosts" => [name] } }),
        pattern,
        env: {}
      )
    end
  end

  def test_route_conflicts_are_rejected
    upstreams = {
      "a" => { "type" => "http", "address" => "127.0.0.1:3128" },
      "b" => { "type" => "http", "address" => "127.0.0.1:3129" }
    }

    err = assert_config_error(
      {
        "version" => 1,
        "upstreams" => upstreams,
        "routes" => {
          "a" => { "domains" => ["Example.com."] },
          "b" => { "domains" => ["example.com"] }
        },
        "default" => "a"
      },
      /route conflict: domains "example.com" is assigned to both "a" and "b"/
    )
    assert_match(/example\.com/, err.message)

    assert_config_error(
      {
        "version" => 1,
        "upstreams" => upstreams,
        "routes" => {
          "a" => { "hosts" => ["API.example.com"] },
          "b" => { "hosts" => ["api.example.com."] }
        },
        "default" => "a"
      },
      /route conflict: hosts "api.example.com" is assigned to both "a" and "b"/
    )
  end

  def test_same_target_duplicates_and_domain_vs_host_same_name_are_allowed
    config = parse_config(
      base_config.merge(
        "routes" => {
          "up" => {
            "domains" => ["example.com", "EXAMPLE.COM."],
            "hosts" => ["example.com", "example.com."]
          }
        }
      )
    )
    assert_equal ["example.com"], config.to_h[:routes]["up"][:domains]
    assert_equal ["example.com"], config.to_h[:routes]["up"][:hosts]

    upstreams = {
      "a" => { "type" => "http", "address" => "127.0.0.1:3128" },
      "b" => { "type" => "http", "address" => "127.0.0.1:3129" }
    }
    config = parse_config(
      {
        "version" => 1,
        "upstreams" => upstreams,
        "routes" => {
          "a" => { "domains" => ["example.com"] },
          "b" => { "hosts" => ["example.com"] }
        },
        "default" => "a"
      }
    )
    assert_equal ["example.com"], config.to_h[:routes]["a"][:domains]
    assert_equal ["example.com"], config.to_h[:routes]["b"][:hosts]
  end

  def test_env_expansion_is_recursive_including_mapping_keys
    yaml = <<~YAML
      version: 1
      listen:
        address: "${LISTEN_ADDR}"
        auth:
          username: "${USER}"
          password: "${PASS}"
      upstreams:
        ${UPSTREAM_NAME}:
          type: socks5
          address: "${UPSTREAM_ADDR}"
          username: "${UP_USER}"
          password: "${UP_PASS}"
      routes:
        ${UPSTREAM_NAME}:
          hosts:
            - "${SUB}.${DOMAIN}."
      default: ${UPSTREAM_NAME}
    YAML
    env = {
      "LISTEN_ADDR" => "127.0.0.1:8080",
      "USER" => "u",
      "PASS" => "p",
      "UPSTREAM_NAME" => "up1",
      "UPSTREAM_ADDR" => "127.0.0.1:1080",
      "UP_USER" => "uu",
      "UP_PASS" => "pp",
      "SUB" => "Api",
      "DOMAIN" => "Example.COM"
    }

    config = Gostmulti::Config.parse(yaml, env: env)
    hash = config.to_h
    assert_equal "127.0.0.1:8080", hash[:listen][:address]
    assert_equal({ username: "u", password: "p" }, hash[:listen][:auth])
    assert hash[:upstreams].key?("up1")
    assert_equal "127.0.0.1:1080", hash[:upstreams]["up1"][:address]
    assert_equal "uu", hash[:upstreams]["up1"][:username]
    assert_equal "pp", hash[:upstreams]["up1"][:password]
    assert_equal ["api.example.com"], hash[:routes]["up1"][:hosts]
    assert_equal "up1", hash[:default]
  end

  def test_env_expansion_supports_symbol_keys_in_env_hash
    yaml = <<~YAML
      version: 1
      listen:
        auth:
          username: user
          password: ${PASS}
      upstreams: {}
      default: direct
    YAML
    config = Gostmulti::Config.parse(yaml, env: { PASS: "secret" })
    assert_equal "secret", config.to_h[:listen][:auth][:password]
  end

  def test_env_expansion_leaves_non_matching_dollar_forms
    yaml = <<~YAML
      version: 1
      listen:
        auth:
          username: user
          password: "$NOT_VAR-${GOOD}-${}"
      upstreams: {}
      default: direct
    YAML
    config = Gostmulti::Config.parse(yaml, env: { "GOOD" => "ok" })
    assert_equal "$NOT_VAR-ok-${}", config.to_h[:listen][:auth][:password]
  end

  def test_missing_env_variables_raise_error
    yaml = <<~YAML
      version: 1
      listen:
        address: "${A}:${B}"
      upstreams: {}
      default: direct
    YAML
    err = assert_raises(Gostmulti::Error) { Gostmulti::Config.parse(yaml, env: {}) }
    assert_equal "undefined environment variables: A, B", err.message

    repeated = <<~YAML
      version: 1
      listen:
        auth:
          username: user
          password: "${A}-${A}"
      upstreams: {}
      default: direct
    YAML
    err = assert_raises(Gostmulti::Error) { Gostmulti::Config.parse(repeated, env: {}) }
    assert_equal "undefined environment variable: A", err.message

    missing_key = <<~YAML
      version: 1
      upstreams: {}
      routes:
        ${MISSING_TARGET}:
          domains: [example.com]
      default: direct
    YAML
    err = assert_raises(Gostmulti::Error) do
      Gostmulti::Config.parse(missing_key, env: {})
    end
    assert_equal "undefined environment variable: MISSING_TARGET", err.message
  end
end
