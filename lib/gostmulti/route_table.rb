# frozen_string_literal: true

require "set"

module Gostmulti
  # Compiles normalized routes into GOST hop nodes.
  class RouteTable
    MAX_PATTERNS_PER_NODE = 256

    attr_reader :nodes, :default_node

    def initialize(config_hash)
      @config = config_hash
      @routes = get(config_hash, :routes) || {}
      @default = get(config_hash, :default)
      @nodes = []
      @rule_keys = Set.new
      @targets_count = 0
      build!
    end

    def stats
      {
        rules: @rule_keys.size,
        nodes: @nodes.size,
        targets: @targets_count
      }
    end

    private

    def build!
      unless @routes.is_a?(Hash)
        raise Error, "routes must be a mapping"
      end

      @targets_count = @routes.size

      @routes.each do |target, route|
        next unless route.is_a?(Hash)

        target_name = target.to_s
        build_kind(target_name, route, :domains, "domain")
        build_kind(target_name, route, :hosts, "host")
      end

      @nodes.sort_by! { |node| [-node[:matcher][:priority], node[:name]] }

      if @default.nil?
        raise Error, "default target is required"
      end

      @default_node = NodeBuilder.build(
        @default.to_s,
        @config,
        name: "default-#{@default}"
      )
    end

    def build_kind(target, route, key, kind)
      entries = get(route, key)
      return unless entries.is_a?(Array)

      normalized = entries.map do |entry|
        entry.to_s.sub(/\.\z/, "").downcase
      end
      normalized.uniq!

      normalized.each { |pattern| @rule_keys.add([kind, pattern]) }

      grouped = normalized.group_by { |pattern| pattern.split(".").size }

      grouped.each do |label_count, patterns|
        sorted = patterns.sort
        priority = kind == "domain" ? 2 * label_count : (2 * label_count) + 1
        chunks = sorted.each_slice(MAX_PATTERNS_PER_NODE).to_a

        chunks.each_with_index do |chunk, index|
          base_name = "route-#{target}-#{kind}-#{label_count}"
          node_name = index.zero? ? base_name : "#{base_name}-p#{index + 1}"

          regex = build_regex(kind, chunk)
          matcher = {
            rule: "HostRegexp(\"#{escape_for_dsl(regex)}\")",
            priority: priority
          }

          node = NodeBuilder.build(
            target,
            @config,
            name: node_name,
            matcher: matcher
          )
          @nodes << node
        end
      end
    end

    def build_regex(kind, patterns)
      alternatives = patterns.map do |pattern|
        pattern.gsub(".") { "\\." }
      end.join("|")

      if kind == "domain"
        "^(?:[^.]+\\.)*(?:#{alternatives})\\.?$"
      else
        "^(?:#{alternatives})\\.?$"
      end
    end

    # GOST parses the argument of HostRegexp("...") as a Go-style quoted
    # string, so backslashes in the regex must be escaped for the DSL. The
    # validated hostname alphabet cannot contain quotes or backslashes, so
    # doubling the backslashes introduced by regex escaping is sufficient.
    def escape_for_dsl(regex)
      regex.gsub("\\") { "\\\\" }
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
