# frozen_string_literal: true

require_relative "../spec_helper"

# Shared constants come from spec_helper.rb / the environment; keep them in
# sync with scripts/common.sh (NEXUS_ADMIN_PASSWORD, NEXUS_PORT) so the seed
# and the checks agree by construction.
nexus_admin_password = ENV.fetch("NEXUS_ADMIN_PASSWORD", "admin123")
nexus_port = ENV.fetch("NEXUS_PORT", "8081")

describe "nexus-vm" do
  it "has docker installed and running" do
    expect(service("docker")).to be_enabled
    expect(service("docker")).to be_running
  end

  describe "runs the pinned nexus container" do
    context command("sudo docker ps --format '{{.Names}} {{.Image}}'") do
      its(:stdout) { should match(/^nexus /) }
    end
  end

  it "serves the Nexus API on #{nexus_port}" do
    expect(port(nexus_port.to_i)).to be_listening
  end

  describe "answers the Nexus API" do
    context command(
      "sudo docker exec nexus curl -fsS -u admin:#{nexus_admin_password} " \
      "http://127.0.0.1:#{nexus_port}/service/rest/v1/repositories -H 'Accept: application/json'"
    ) do
      its(:exit_status) { should eq 0 }
    end
  end

  describe "serves the pinned RKE2 tarball through the raw proxy" do
    context command(
      "sudo docker exec nexus curl -fsS -m 120 -u admin:#{nexus_admin_password} " \
      "http://127.0.0.1:#{nexus_port}/repository/rke2-tarball-proxy/rke2.linux-amd64.tar.gz -w '%{http_code}' -o /dev/null"
    ) do
      its(:stdout) { should eq "200" }
    end
  end
end
