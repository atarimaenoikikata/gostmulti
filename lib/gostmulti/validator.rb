# frozen_string_literal: true

module Gostmulti
  # Validates and normalizes the parsed user configuration.
  class Validator
    TOP_LEVEL_KEYS = %w[version listen upstreams routes default].freeze
    LISTEN_KEYS = %w[mode address http_address socks_address auth].freeze
    UPSTREAM_KEYS = %w[type address username password server_name].freeze
    ROUTE_KEYS = %w[domains hosts].freeze
    AUTH_KEYS = %w[username password].freeze

    RESERVED_TARGETS = %w[direct reject].freeze
    UPSTREAM_NAME_RE = /\A[A-Za-z0-9][A-Za-z0-9_-]*\z/
    UPSTREAM_TYPES = %w[socks5 socks socks5h socks4 http https].freeze
    TYPE_ALIASES = {
      "socks" => "socks5",
      "socks5h" => "socks5"
    }.freeze

    def initialize(raw)
      @raw = raw
      @errors = []
    end

    def validate
      unless @raw.is_a?(Hash)
        raise Error, "configuration must be a mapping"
      end

      check_unknown_keys(@raw, TOP_LEVEL_KEYS, "configuration")
      validate_version
      listen = validate_listen
      upstreams, defined_targets = validate_upstreams
      routes = validate_routes(upstreams, defined_targets)
      default = validate_default(defined_targets)

      raise Error, @errors.join("; ") unless @errors.empty?

      {
        listen: listen,
        upstreams: upstreams,
        routes: routes,
        default: default
      }
    end

    private

    def add_error(message)
      @errors << message
    end

    def check_unknown_keys(hash, allowed, path)
      hash.each_key do |key|
        next if key.is_a?(String) && allowed.include?(key)

        add_error("unknown key #{key.inspect} in #{path}")
      end
    end

    def validate_version
      unless @raw.key?("version")
        add_error("version is required")
        return
      end

      version = @raw["version"]
      unless version.is_a?(Integer) && version == 1
        add_error("version must be integer 1")
      end
    end

    def validate_listen
      defaults = {
        mode: "auto",
        address: ":8080",
        http_address: nil,
        socks_address: nil,
        auth: nil
      }

      unless @raw.key?("listen")
        return defaults
      end

      raw = @raw["listen"]
      unless raw.is_a?(Hash)
        add_error("listen must be a mapping")
        return defaults
      end

      check_unknown_keys(raw, LISTEN_KEYS, "listen")

      mode = raw.key?("mode") ? raw["mode"] : "auto"
      mode_valid = mode.is_a?(String) && %w[auto split].include?(mode)
      unless mode_valid
        add_error("listen.mode must be \"auto\" or \"split\"")
      end

      auth = validate_auth(raw["auth"], "listen.auth") if raw.key?("auth")

      result = {
        mode: mode_valid ? mode : "auto",
        address: nil,
        http_address: nil,
        socks_address: nil,
        auth: auth
      }

      if mode_valid
        if mode == "auto"
          if raw.key?("http_address")
            add_error("listen.http_address is not allowed in auto mode")
          end
          if raw.key?("socks_address")
            add_error("listen.socks_address is not allowed in auto mode")
          end

          address = raw.key?("address") ? raw["address"] : ":8080"
          if (err = Address.error_for(address, "listen.address"))
            add_error(err)
          end
          result[:address] = address
        else
          if raw.key?("address")
            add_error("listen.address is not allowed in split mode")
          end

          http_address = raw.key?("http_address") ? raw["http_address"] : ":8080"
          socks_address = raw.key?("socks_address") ? raw["socks_address"] : ":1080"

          if (err = Address.error_for(http_address, "listen.http_address"))
            add_error(err)
          end
          if (err = Address.error_for(socks_address, "listen.socks_address"))
            add_error(err)
          end

          result[:http_address] = http_address
          result[:socks_address] = socks_address
        end
      end

      result
    end

    def validate_auth(raw, path)
      unless raw.is_a?(Hash)
        add_error("#{path} must be a mapping")
        return nil
      end

      check_unknown_keys(raw, AUTH_KEYS, path)

      username = validate_required_string(raw, "username", path)
      password = validate_required_string(raw, "password", path)
      return nil if username.nil? || password.nil?

      { username: username, password: password }
    end

    def validate_required_string(raw, key, path)
      field = "#{path}.#{key}"
      unless raw.key?(key)
        add_error("#{field} is required")
        return nil
      end

      value = raw[key]
      unless value.is_a?(String) && !value.empty?
        add_error("#{field} must be a non-empty string")
        return nil
      end

      value
    end

    # Returns [normalized_upstreams, defined_targets].
    def validate_upstreams
      normalized = {}

      unless @raw.key?("upstreams")
        add_error("upstreams is required")
        return [normalized, RESERVED_TARGETS.dup]
      end

      raw_upstreams = @raw["upstreams"]
      unless raw_upstreams.is_a?(Hash)
        add_error("upstreams must be a mapping")
        return [normalized, RESERVED_TARGETS.dup]
      end

      defined_targets = RESERVED_TARGETS.dup
      raw_upstreams.each_key do |name|
        defined_targets << name if name.is_a?(String)
      end

      raw_upstreams.each do |name, raw|
        path = "upstreams.#{name}"

        unless name.is_a?(String) && name.match?(UPSTREAM_NAME_RE)
          add_error("upstream name #{name.inspect} is invalid; must match [A-Za-z0-9][A-Za-z0-9_-]*")
          next
        end

        if RESERVED_TARGETS.include?(name)
          add_error("upstream name #{name.inspect} is reserved")
          next
        end

        unless raw.is_a?(Hash)
          add_error("#{path} must be a mapping")
          next
        end

        check_unknown_keys(raw, UPSTREAM_KEYS, path)

        type = validate_upstream_type(raw, path)
        address = validate_upstream_address(raw, path)
        username, password = validate_upstream_credentials(raw, path)
        server_name = validate_upstream_server_name(raw, path, type)

        normalized[name] = {
          type: type,
          address: address,
          username: username,
          password: password,
          server_name: server_name
        }
      end

      [normalized, defined_targets]
    end

    def validate_upstream_type(raw, path)
      field = "#{path}.type"
      unless raw.key?("type")
        add_error("#{field} is required")
        return nil
      end

      value = raw["type"]
      unless value.is_a?(String) && UPSTREAM_TYPES.include?(value)
        add_error("#{field} must be one of: #{UPSTREAM_TYPES.join(", ")}")
        return nil
      end

      TYPE_ALIASES.fetch(value, value)
    end

    def validate_upstream_address(raw, path)
      field = "#{path}.address"
      unless raw.key?("address")
        add_error("#{field} is required")
        return nil
      end

      value = raw["address"]
      if (err = Address.error_for(value, field))
        add_error(err)
      end
      value
    end

    def validate_upstream_credentials(raw, path)
      has_username = raw.key?("username")
      has_password = raw.key?("password")

      unless has_username || has_password
        return [nil, nil]
      end

      username = nil
      password = nil

      if has_username
        value = raw["username"]
        if value.is_a?(String) && !value.empty?
          username = value
        else
          add_error("#{path}.username must be a non-empty string")
        end
      end

      if has_password
        value = raw["password"]
        if value.is_a?(String) && !value.empty?
          password = value
        else
          add_error("#{path}.password must be a non-empty string")
        end
      end

      if !has_username || !has_password
        add_error("#{path} must specify both username and password when either is present")
      end

      [username, password]
    end

    def validate_upstream_server_name(raw, path, type)
      return nil unless raw.key?("server_name")

      value = raw["server_name"]
      if type != "https"
        add_error("#{path}.server_name is only allowed for https upstreams")
        return nil
      end

      unless value.is_a?(String) && !value.empty?
        add_error("#{path}.server_name must be a non-empty string")
        return nil
      end

      value
    end

    def validate_routes(_upstreams, defined_targets)
      normalized = {}
      return normalized unless @raw.key?("routes")

      raw_routes = @raw["routes"]
      return normalized if raw_routes.nil?

      unless raw_routes.is_a?(Hash)
        add_error("routes must be a mapping")
        return normalized
      end

      domain_owners = {}
      host_owners = {}

      raw_routes.each do |target, raw|
        unless target.is_a?(String)
          add_error("route target #{target.inspect} must be a string")
          next
        end

        path = "routes.#{target}"

        unless defined_targets.include?(target)
          add_error("#{path} refers to undefined target #{target.inspect}; must be a defined upstream, \"direct\", or \"reject\"")
        end

        unless raw.is_a?(Hash)
          add_error("#{path} must be a mapping")
          next
        end

        check_unknown_keys(raw, ROUTE_KEYS, path)

        domains = validate_route_list(raw, target, "domains", domain_owners)
        hosts = validate_route_list(raw, target, "hosts", host_owners)

        if empty_route_entry?(raw)
          add_error("#{path} must define at least one domain or host")
        end

        normalized[target] = {
          domains: domains,
          hosts: hosts
        }
      end

      normalized
    end

    def empty_route_entry?(raw)
      domains = raw["domains"]
      hosts = raw["hosts"]
      domains_empty = !raw.key?("domains") || (domains.is_a?(Array) && domains.empty?)
      hosts_empty = !raw.key?("hosts") || (hosts.is_a?(Array) && hosts.empty?)
      domains_empty && hosts_empty
    end

    def validate_route_list(raw, target, kind, owners)
      result = []
      return result unless raw.key?(kind)

      path = "routes.#{target}.#{kind}"
      list = raw[kind]

      unless list.is_a?(Array)
        add_error("#{path} must be a list")
        return result
      end

      seen_local = {}
      list.each_with_index do |entry, index|
        unless entry.is_a?(String)
          add_error("#{path}[#{index}] must be a string")
          next
        end

        normalized, err = Hostname.validate(entry)
        if err
          add_error("#{path}[#{index}] #{err}")
          next
        end

        next if seen_local[normalized]

        seen_local[normalized] = true
        owner = owners[normalized]
        if owner && owner != target
          add_error("route conflict: #{kind} #{normalized.inspect} is assigned to both #{owner.inspect} and #{target.inspect}")
        elsif owner.nil?
          owners[normalized] = target
        end

        result << normalized
      end

      result
    end

    def validate_default(defined_targets)
      unless @raw.key?("default")
        add_error("default is required")
        return nil
      end

      value = @raw["default"]
      unless value.is_a?(String)
        add_error("default must be a string")
        return nil
      end

      unless defined_targets.include?(value)
        add_error("default #{value.inspect} must be a defined upstream, \"direct\", or \"reject\"")
      end

      value
    end
  end
end
