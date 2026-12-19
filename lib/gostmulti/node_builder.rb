# frozen_string_literal: true

module Gostmulti
  # Builds GOST hop node hashes for a target (upstream, direct, or reject).
  module NodeBuilder
    module_function

    def build(target, config_hash, name:, matcher: nil)
      node = { name: name }
      node[:matcher] = matcher if matcher

      case target
      when "direct"
        node[:connector] = { type: "virtual" }
        node[:dialer] = { type: "virtual" }
      when "reject"
        node[:connector] = { type: "virtual", metadata: { action: "reject" } }
        node[:dialer] = { type: "virtual" }
      else
        upstream = lookup_upstream(config_hash, target)
        raise Error, "unknown target: #{target.inspect}" unless upstream

        upstream_type = get(upstream, :type)
        node[:addr] = get(upstream, :address)

        connector_type = case upstream_type
                         when "https", "http" then "http"
                         when "socks5" then "socks5"
                         when "socks4" then "socks4"
                         else
                           raise Error, "unsupported upstream type: #{upstream_type.inspect}"
                         end

        connector = { type: connector_type }
        username = get(upstream, :username)
        password = get(upstream, :password)
        if username || password
          connector[:auth] = { username: username, password: password }
        end
        node[:connector] = connector

        if upstream_type == "https"
          tls = { secure: true }
          server_name = get(upstream, :server_name)
          tls[:serverName] = server_name if server_name
          node[:dialer] = { type: "tls", tls: tls }
        else
          node[:dialer] = { type: "tcp" }
        end
      end

      node
    end

    def lookup_upstream(config_hash, target)
      upstreams = get(config_hash, :upstreams)
      return nil unless upstreams.is_a?(Hash)

      upstreams[target] || upstreams[target.to_sym]
    end

    def get(hash, key)
      return nil unless hash.is_a?(Hash)

      if hash.key?(key)
        hash[key]
      elsif hash.key?(key.to_s)
        hash[key.to_s]
      end
    end
  end
end
