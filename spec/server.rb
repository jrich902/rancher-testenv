# frozen_string_literal: true

require_relative "../spec_helper"

describe "rke2-server" do
  it "is installed and running" do
    expect(service("rke2-server")).to be_enabled
    expect(service("rke2-server")).to be_running
  end

  it "has the cluster kubeconfig in place" do
    expect(file("/etc/rancher/rke2/rke2.yaml")).to exist
  end

  it "has a generated node-token" do
    expect(file("/var/lib/rancher/rke2/server/node-token")).to exist
  end

  it "has kubectl available to root" do
    expect(file("/var/lib/rancher/rke2/bin/kubectl")).to exist
  end

  it "is serving the API on 6443" do
    expect(port(6443)).to be_listening
  end
end
