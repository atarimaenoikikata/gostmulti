# frozen_string_literal: true

require_relative "test_helper"

class RouteTableTest < GostmultiTestCase
  def config_with_routes(routes, default: "direct", upstreams: nil)
    upstreams ||= %w[a b c fallback].each_with_object({}) do |name, out|
      out[name] = { "type" => "http", "address" => "127.0.0.1:8080" }
    end
    normalized_config(
      {
        "version" => 1,
        "upstreams" => upstreams,
        "routes" => routes,
        "default" => default
      }
    )
  end

  def test_priority_formula_grouping_and_sorting
    table = Gostmulti::RouteTable.new(
      config_with_routes(
        {
          "a" => {
            "domains" => [
              "example.com",
              "other.net",
              "sub.example.com",
              "deep.sub.example.com"
            ],
            "hosts" => ["api.example.com", "exact.sub.example.com"]
          },
          "b" => { "domains" => ["example.org"] }
        },
        default: "a"
      )
    )

    assert_equal(
      %w[
        route-a-host-4
        route-a-domain-4
        route-a-host-3
        route-a-domain-3
        route-a-domain-2
        route-b-domain-2
      ],
      table.nodes.map { |node| node[:name] }
    )

    priorities = table.nodes.to_h { |node| [node[:name], node[:matcher][:priority]] }
    assert_equal(
      {
        "route-a-host-4" => 9,
        "route-a-domain-4" => 8,
        "route-a-host-3" => 7,
        "route-a-domain-3" => 6,
        "route-a-domain-2" => 4,
        "route-b-domain-2" => 4
      },
      priorities
    )

    assert_equal "default-a", table.default_node[:name]
    refute table.default_node.key?(:matcher)
    refute_includes table.nodes.map { |node| node[:name] }, "default-a"
    assert_equal({ rules: 7, nodes: 6, targets: 2 }, table.stats)
  end

  def test_regex_construction_for_exact_hosts_and_domains
    table = Gostmulti::RouteTable.new(
      config_with_routes(
        {
          "a" => {
            "domains" => ["www.example.com", "api.example.com"],
            "hosts" => ["www.example.com", "api.example.com"]
          }
        },
        default: "a"
      )
    )

    domain_node = table.nodes.find { |node| node[:name] == "route-a-domain-3" }
    host_node = table.nodes.find { |node| node[:name] == "route-a-host-3" }

    assert_equal 6, domain_node[:matcher][:priority]
    assert_equal 7, host_node[:matcher][:priority]

    domain_logical = "^(?:[^.]+\\.)*(?:api\\.example\\.com|www\\.example\\.com)\\.?$"
    host_logical = "^(?:api\\.example\\.com|www\\.example\\.com)\\.?$"

    assert_equal expected_dsl_rule(domain_logical), domain_node[:matcher][:rule]
    assert_equal expected_dsl_rule(host_logical), host_node[:matcher][:rule]
    assert_equal domain_logical, logical_regex_from_dsl(domain_node[:matcher][:rule])
    assert_equal host_logical, logical_regex_from_dsl(host_node[:matcher][:rule])

    assert_equal({ rules: 4, nodes: 2, targets: 1 }, table.stats)
  end

  def test_chunking_at_256_patterns_keeps_priority_and_adds_p_suffix
    domains = (0...600).map { |index| format("d%03d.test", index) }
    table = Gostmulti::RouteTable.new(
      config_with_routes({ "a" => { "domains" => domains } }, default: "a")
    )

    assert_equal 3, table.nodes.size
    assert_equal(
      %w[route-a-domain-2 route-a-domain-2-p2 route-a-domain-2-p3],
      table.nodes.map { |node| node[:name] }
    )
    assert_equal [4, 4, 4], table.nodes.map { |node| node[:matcher][:priority] }

    chunk_ids = table.nodes.map do |node|
      logical = logical_regex_from_dsl(node[:matcher][:rule])
      assert logical.start_with?("^(?:[^.]+\\.)*(?:"), "unexpected domain regex: #{logical.inspect}"
      assert logical.end_with?("\\.?$"), "unexpected domain regex suffix: #{logical.inspect}"
      logical.scan(/d\d{3}/)
    end

    assert_equal [256, 256, 88], chunk_ids.map(&:size)
    assert_equal %w[d000 d001], chunk_ids[0].first(2)
    assert_equal "d255", chunk_ids[0].last
    assert_equal "d256", chunk_ids[1].first
    assert_equal "d511", chunk_ids[1].last
    assert_equal "d512", chunk_ids[2].first
    assert_equal "d599", chunk_ids[2].last
    assert_equal((0...600).map { |index| format("d%03d", index) }, chunk_ids.flatten)
    assert_equal({ rules: 600, nodes: 3, targets: 1 }, table.stats)
  end

  def test_stats_deduplicate_patterns_within_a_target
    table = Gostmulti::RouteTable.new(
      config_with_routes(
        {
          "a" => {
            "domains" => ["Example.com.", "example.com", "example.com", "a.example.com"],
            "hosts" => ["API.example.com", "api.example.com."]
          },
          "direct" => { "hosts" => ["local.test", "LOCAL.TEST."] }
        },
        default: "direct"
      )
    )

    assert_equal({ rules: 4, nodes: 4, targets: 2 }, table.stats)
    assert_equal(
      %w[
        route-a-host-3
        route-a-domain-3
        route-direct-host-2
        route-a-domain-2
      ],
      table.nodes.map { |node| node[:name] }
    )
  end

  def test_default_node_for_upstream_direct_and_reject
    upstream_default = Gostmulti::RouteTable.new(
      config_with_routes({ "a" => { "domains" => ["example.com"] } }, default: "a")
    ).default_node
    assert_equal "default-a", upstream_default[:name]
    refute upstream_default.key?(:matcher)
    assert_equal "127.0.0.1:8080", upstream_default[:addr]
    assert_equal({ type: "http" }, upstream_default[:connector])
    assert_equal({ type: "tcp" }, upstream_default[:dialer])

    direct_table = Gostmulti::RouteTable.new(
      normalized_config({ "version" => 1, "upstreams" => {}, "default" => "direct" })
    )
    direct_default = direct_table.default_node
    assert_equal "default-direct", direct_default[:name]
    refute direct_default.key?(:matcher)
    refute direct_default.key?(:addr)
    assert_equal({ type: "virtual" }, direct_default[:connector])
    assert_equal({ type: "virtual" }, direct_default[:dialer])
    assert_equal({ rules: 0, nodes: 0, targets: 0 }, direct_table.stats)

    reject_table = Gostmulti::RouteTable.new(
      normalized_config({ "version" => 1, "upstreams" => {}, "default" => "reject" })
    )
    reject_default = reject_table.default_node
    assert_equal "default-reject", reject_default[:name]
    refute reject_default.key?(:matcher)
    refute reject_default.key?(:addr)
    assert_equal(
      { type: "virtual", metadata: { action: "reject" } },
      reject_default[:connector]
    )
    assert_equal({ type: "virtual" }, reject_default[:dialer])
  end

  def test_route_table_accepts_string_keys
    table = Gostmulti::RouteTable.new(
      {
        "routes" => { "up" => { "domains" => ["example.com"] } },
        "upstreams" => {
          "up" => { "type" => "http", "address" => "127.0.0.1:8080" }
        },
        "default" => "up"
      }
    )

    assert_equal 1, table.nodes.size
    assert_equal "route-up-domain-2", table.nodes.first[:name]
    assert_equal "default-up", table.default_node[:name]
  end

  def test_route_table_errors
    err = assert_raises(Gostmulti::Error) do
      Gostmulti::RouteTable.new({ routes: [], upstreams: {}, default: "direct" })
    end
    assert_match(/routes must be a mapping/, err.message)

    err = assert_raises(Gostmulti::Error) do
      Gostmulti::RouteTable.new({ routes: {}, upstreams: {} })
    end
    assert_match(/default target is required/, err.message)

    err = assert_raises(Gostmulti::Error) do
      Gostmulti::RouteTable.new({ routes: {}, upstreams: {}, default: "missing" })
    end
    assert_match(/unknown target: "missing"/, err.message)

    err = assert_raises(Gostmulti::Error) do
      Gostmulti::RouteTable.new(
        {
          routes: {},
          upstreams: { "up" => { type: "ftp", address: "127.0.0.1:1" } },
          default: "up"
        }
      )
    end
    assert_match(/unsupported upstream type: "ftp"/, err.message)
  end
end
