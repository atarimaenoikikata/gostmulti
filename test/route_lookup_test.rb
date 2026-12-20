# frozen_string_literal: true

require_relative "test_helper"

class RouteLookupTest < GostmultiTestCase
  def lookup_for(hash, host)
    config = parse_config(hash)
    Gostmulti::RouteLookup.new(config.to_h).lookup(host)
  end

  def route_config(routes, default: "fallback")
    {
      "version" => 1,
      "upstreams" => {
        "fallback" => { "type" => "socks5", "address" => "127.0.0.1:1080" },
        "alpha" => { "type" => "socks5", "address" => "127.0.0.1:1081" },
        "beta" => { "type" => "socks5", "address" => "127.0.0.1:1082" }
      },
      "routes" => routes,
      "default" => default
    }
  end

  def test_exact_host_beats_domain_and_more_specific_domain_wins
    hash = route_config({
      "alpha" => { "domains" => ["example.com"] },
      "beta" => { "domains" => ["api.example.com"], "hosts" => ["api.example.com"] }
    })

    result = lookup_for(hash, "api.example.com")
    assert_equal "beta", result.target
    assert_equal "host", result.kind
    assert_equal "api.example.com", result.pattern
    assert_equal 7, result.priority

    result = lookup_for(hash, "deep.api.example.com")
    assert_equal "beta", result.target
    assert_equal "domain", result.kind
    assert_equal "api.example.com", result.pattern
    assert_equal 6, result.priority

    result = lookup_for(hash, "www.example.com")
    assert_equal "alpha", result.target
    assert_equal "domain", result.kind
    assert_equal "example.com", result.pattern
    assert_equal 4, result.priority
  end

  def test_domain_matches_apex_and_subdomains_only
    hash = route_config({ "alpha" => { "domains" => ["example.com"] } })

    assert_equal "alpha", lookup_for(hash, "example.com").target
    assert_equal "alpha", lookup_for(hash, "a.b.example.com").target

    result = lookup_for(hash, "notexample.com")
    assert result.default?
    assert_equal "fallback", result.target
    assert_equal 0, result.priority
  end

  def test_exact_host_can_override_a_domain_for_the_same_name
    hash = route_config({
      "alpha" => { "domains" => ["example.com"] },
      "beta" => { "hosts" => ["example.com"] }
    })

    result = lookup_for(hash, "example.com")
    assert_equal "beta", result.target
    assert_equal "host", result.kind
    assert_equal 5, result.priority

    result = lookup_for(hash, "sub.example.com")
    assert_equal "alpha", result.target
    assert_equal "domain", result.kind
    assert_equal 4, result.priority
  end

  def test_lookup_normalizes_case_and_trailing_dot
    hash = route_config({ "alpha" => { "hosts" => ["api.example.com"] } })

    result = lookup_for(hash, "API.Example.COM.")
    assert_equal "api.example.com", result.host
    assert_equal "alpha", result.target
    assert_equal "host", result.kind
  end

  def test_ip_literals_use_default
    hash = route_config({ "alpha" => { "domains" => ["example.com"] } }, default: "reject")

    result = lookup_for(hash, "127.0.0.1")
    assert result.default?
    assert_equal "reject", result.target
    assert_equal "127.0.0.1", result.host

    result = lookup_for(hash, "[::1]")
    assert result.default?
    assert_equal "reject", result.target
  end

  def test_invalid_hostname_raises
    hash = route_config({ "alpha" => { "domains" => ["example.com"] } })

    [
      "http://example.com",
      "example.com:443",
      "*.example.com",
      ".example.com",
      "bad..example.com",
      "exa mple.com",
      ""
    ].each do |host|
      err = assert_raises(Gostmulti::Error) { lookup_for(hash, host) }
      assert_match(/\Ainvalid hostname: /, err.message)
    end
  end

  def test_result_string_formats
    hash = route_config({
      "alpha" => { "domains" => ["example.com"], "hosts" => ["api.example.com"] }
    }, default: "reject")

    config = parse_config(hash)
    lookup = Gostmulti::RouteLookup.new(config.to_h)

    assert_equal "api.example.com -> alpha (host api.example.com, priority 7)",
                 lookup.lookup("api.example.com").to_s
    assert_equal "www.example.com -> alpha (domain example.com, priority 4)",
                 lookup.lookup("www.example.com").to_s
    assert_equal "unknown.example -> reject (default, priority 0)",
                 lookup.lookup("unknown.example").to_s
  end
end
