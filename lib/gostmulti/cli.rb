# frozen_string_literal: true

require "optparse"
require "tempfile"

module Gostmulti
  # Command-line interface for gostmulti.
  class CLI
    USAGE = <<~TEXT
      Usage: gostmulti <command> [options]

      Commands:
        generate INPUT [options]   Generate GOST config from INPUT
        route INPUT HOST           Show which target HOST would use
        version                    Print version
        --help                     Show this help

      Run 'gostmulti generate --help' or 'gostmulti route --help' for options.
    TEXT

    GENERATE_USAGE = <<~TEXT
      Usage: gostmulti generate INPUT [-o OUTPUT] [--check] [--stdout]

      Options:
        -o, --output FILE   Write config atomically to FILE (mode 0600)
            --check         Validate only and print statistics
            --stdout        Write config to stdout (default)
        -h, --help          Show this help
    TEXT

    ROUTE_USAGE = <<~TEXT
      Usage: gostmulti route INPUT HOST

      Print which configured target HOST would use, without sending a request.

      Options:
        -h, --help          Show this help
    TEXT

    def self.run(argv, stdout: $stdout, stderr: $stderr, env: ENV)
      args = argv.dup
      command = args.shift

      case command
      when "--help", "-h"
        stdout.puts USAGE
        0
      when "version"
        if args.empty?
          stdout.puts "gostmulti #{VERSION}"
          0
        else
          usage_error(stderr, "version does not accept arguments")
        end
      when "generate"
        run_generate(args, stdout: stdout, stderr: stderr, env: env)
      when "route"
        run_route(args, stdout: stdout, stderr: stderr, env: env)
      when nil
        usage_error(stderr, "missing command")
      else
        usage_error(stderr, "unknown command: #{command}")
      end
    rescue Error => e
      stderr.puts "error: #{e.message}"
      1
    rescue SystemCallError, IOError => e
      stderr.puts "error: #{e.message}"
      1
    end

    def self.run_generate(args, stdout:, stderr:, env:)
      options = { output: nil, check: false, stdout: false, help: false }

      parser = OptionParser.new do |opts|
        opts.banner = GENERATE_USAGE
        opts.on("-o", "--output FILE", "Write config atomically to FILE (mode 0600)") do |file|
          options[:output] = file
        end
        opts.on("--check", "Validate only and print statistics") do
          options[:check] = true
        end
        opts.on("--stdout", "Write config to stdout") do
          options[:stdout] = true
        end
        opts.on("-h", "--help", "Show this help") do
          options[:help] = true
        end
      end

      positional = begin
        parser.parse(args)
      rescue OptionParser::ParseError => e
        return usage_error(stderr, e.message)
      end

      if options[:help]
        stdout.puts parser
        return 0
      end

      if options[:output] && options[:stdout]
        return usage_error(stderr, "-o/--output and --stdout cannot be used together")
      end

      if options[:check] && options[:output]
        return usage_error(stderr, "--check and -o/--output cannot be used together")
      end

      if positional.empty?
        return usage_error(stderr, "generate requires an INPUT file")
      end

      if positional.length > 1
        return usage_error(stderr, "generate accepts only one INPUT file")
      end

      input = positional.first
      config = Config.load_file(input, env: env)

      if options[:check]
        stats = RouteTable.new(config.to_h).stats
        stdout.puts "OK: #{stats[:rules]} rules, #{stats[:nodes]} specific nodes, #{stats[:targets]} targets"
        return 0
      end

      yaml = Generator.new(config.to_h).to_yaml

      if options[:output]
        write_atomic(options[:output], yaml)
      else
        stdout.write(yaml)
      end

      0
    end

    def self.run_route(args, stdout:, stderr:, env:)
      options = { help: false }

      parser = OptionParser.new do |opts|
        opts.banner = ROUTE_USAGE
        opts.on("-h", "--help", "Show this help") do
          options[:help] = true
        end
      end

      positional = begin
        parser.parse(args)
      rescue OptionParser::ParseError => e
        return usage_error(stderr, e.message)
      end

      if options[:help]
        stdout.puts parser
        return 0
      end

      if positional.length < 2
        return usage_error(stderr, "route requires an INPUT file and HOST")
      end

      if positional.length > 2
        return usage_error(stderr, "route accepts only an INPUT file and HOST")
      end

      input, host = positional
      config = Config.load_file(input, env: env)
      result = RouteLookup.new(config.to_h).lookup(host)
      stdout.puts result
      0
    end

    def self.write_atomic(path, content)
      path = path.to_s
      dir = File.dirname(path)
      base = File.basename(path)
      tmp_path = nil
      file = nil

      begin
        file = Tempfile.create([".#{base}.", ".tmp"], dir)
        tmp_path = file.path
        file.binmode
        file.write(content)
        file.flush
        begin
          file.fsync
        rescue SystemCallError, IOError
          # fsync is best-effort
        end
        File.chmod(0o600, tmp_path)
        file.close
        file = nil
        File.rename(tmp_path, path)
        tmp_path = nil
      rescue SystemCallError, IOError => e
        raise Error, "cannot write #{path}: #{e.message}"
      ensure
        if file
          begin
            file.close unless file.closed?
          rescue StandardError
            nil
          end
        end
        if tmp_path
          begin
            File.unlink(tmp_path)
          rescue SystemCallError
            nil
          end
        end
      end
    end

    def self.usage_error(stderr, message)
      stderr.puts "error: #{message}"
      2
    end
  end
end
