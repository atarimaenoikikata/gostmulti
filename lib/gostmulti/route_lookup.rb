# frozen_string_literal: true

module Gostmulti
  # Determines which configured target would handle a hostname without making a
  # network request. The matching rules mirror the generated GOST node matchers.
  class RouteLookup
    Result = Struct.new(:host, :target, :kind, :pattern, :priority, keyword_init: true) do
      def default?
        kind == "default"
      end

      def to_s
        if default?
          "#{host} -> #{target} (default, priority 0)"
        else
          "#{host} -> #{target} (#{kind} #{pattern}, priority #{priority})"
        end
      end
    end

    Rule = Struct.new(:kind, :pattern, :target, :priority, keyword_init: true)

    def initialize(config_hash)
      @config = config_hash
      @routes = get(config_hash, :routes) || {}
      @default = get(config_hash, :default)
      raise Error, "routes must be a mapping" unless @routes.is_a?(Hash)
      raise Error, "default target is required" if @default.nil?

      @default = @default.to_s
      @rules = []
      build_rules
    end

    def lookup(raw_host)
      raw_host = raw_host.to_s
      return default_result(raw_host) if ip_literal?(raw_host)

      host, error = Hostname.validate(raw_host)
      raise Error, "invalid hostname: #{error}" if error

      best = nil
      @rules.each do |rule|
        next unless match?(rule, host)

        best = rule if best.nil? || rule.priority > best.priority
      end

      if best
        Result.new(
          host: host,
          target: best.target,
          kind: best.kind,
          pattern: best.pattern,
          priority: best.priority
        )
      else
        default_result(host)
      end
    end

    private

    def build_rules
      @routes.each do |target, route|
        next unless route.is_a?(Hash)

        add_rules(target.to_s, get(route, :hosts), "host")
        add_rules(target.to_s, get(route, :domains), "domain")
      end
    end

    def add_rules(target, entries, kind)
      return unless entries.is_a?(Array)

      entries.map { |entry| entry.to_s.sub(/\.\z/, "").downcase }.uniq.each do |pattern|
        label_count = pattern.split(".").size
        priority = kind == "host" ? (2 * label_count) + 1 : 2 * label_count
        @rules << Rule.new(
          kind: kind,
          pattern: pattern,
          target: target,
          priority: priority
        )
      end
    end

    def match?(rule, host)
      case rule.kind
      when "host"
        host == rule.pattern
      when "domain"
        host == rule.pattern || host.end_with?(".#{rule.pattern}")
      else
        false
      end
    end

    def default_result(host)
      Result.new(
        host: host,
        target: @default,
        kind: "default",
        pattern: nil,
        priority: 0
      )
    end

    def ip_literal?(value)
      return true if Hostname.ip_address?(value)

      value.start_with?("[") && value.end_with?("]") && Hostname.ip_address?(value[1..-2])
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
