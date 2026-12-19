#!/usr/bin/env ruby
# frozen_string_literal: true

# Runs as the s6-overlay CMD. s6-overlay diverts SIGUSR1 from PID 1 to this
# process (S6_CMD_RECEIVE_SIGNALS=1), so the container can regenerate the
# config and ask GOST to reload without restarting the container.

$stdout.sync = true
$stderr.sync = true

ROUTES = ENV.fetch("GOSTMULTI_ROUTES", "/etc/gostmulti/routes.yml")
CONFIG = ENV.fetch("GOSTMULTI_CONFIG", "/run/gostmulti/gost.yaml")
GOST_SERVICE = ENV.fetch("GOSTMULTI_GOST_SERVICE", "/run/service/gost")
GENERATOR = ENV.fetch("GOSTMULTI_GENERATOR", "gostmulti")
S6_SVC = ENV.fetch("GOSTMULTI_S6_SVC", "s6-svc")

reload_requested = false
stop_requested = false

Signal.trap("USR1") { reload_requested = true }
%w[TERM INT QUIT].each do |signal|
  Signal.trap(signal) { stop_requested = true }
end

def log(message)
  $stdout.puts("[gostmulti] #{message}")
end

def regenerate_config
  system(GENERATOR, "generate", ROUTES, "-o", CONFIG)
end

def reload_gost
  system(S6_SVC, "-h", GOST_SERVICE)
end

log "reload controller ready; send SIGUSR1 to regenerate config and reload gost"

loop do
  break if stop_requested

  unless reload_requested
    sleep 0.2
    next
  end

  reload_requested = false
  log "regenerating #{CONFIG} from #{ROUTES}"

  unless regenerate_config
    status = $?
    detail = if status.nil?
               "command failed"
             elsif status.exitstatus
               "exit #{status.exitstatus}"
             else
               "signal #{status.termsig}"
             end
    log "config generation failed (#{detail}); keeping the current config"
    next
  end

  break if stop_requested

  if reload_gost
    log "config regenerated; sent SIGHUP to gost"
  else
    log "config regenerated, but signaling gost failed"
  end
end

log "shutting down"
