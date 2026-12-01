# frozen_string_literal: true

require_relative "../spec_helper"

describe "rke2-agent" do
  it "is installed and running" do
    expect(service("rke2-agent")).to be_enabled
    expect(service("rke2-agent")).to be_running
  end

  it "joins the server over the cluster VLAN" do
    expect(file("/etc/rancher/rke2/config.yaml")
      .content).to include("server: https://192.168.123.10:9345")
  end

  it "pins its own cluster IP in config.yaml" do
    expect(file("/etc/rancher/rke2/config.yaml")
      .content).to include("node-ip: 192.168.123.11")
  end
end
