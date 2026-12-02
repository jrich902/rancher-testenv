# frozen_string_literal: true

require "serverspec"

# One failsafe: the host/port come from the environment so the Makefile can
# drive a single run per VM (see spec/ dir and Makefile `check` target).
host = ENV.fetch("SERVERSPEC_HOST", "127.0.0.1")
port = ENV.fetch("SERVERSPEC_PORT", "10022")
user = ENV.fetch("SERVERSPEC_USER", ENV.fetch("DEFAULT_USER", "ubuntu"))
key  = ENV.fetch("SERVERSPEC_KEY", File.expand_path("~/.ssh/id_ed25519"))

set :backend, :ssh
set :host, host
set :ssh_options, {
  user: user,
  port: port.to_i,
  keys: [key],
  keepalive: false,
  timeout: 20,
  # Noninteractive: no password prompts, key-only auth
  non_interactive: true,
}
