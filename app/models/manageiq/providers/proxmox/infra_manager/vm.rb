require 'shellwords'

class ManageIQ::Providers::Proxmox::InfraManager::Vm < ManageIQ::Providers::InfraManager::Vm
  include Operations
  include Reconfigure
  include RemoteConsole

  supports :fetch_logs do
    if !ext_management_system
      _("The VM is not connected to a Provider")
    elsif power_state != "on"
      _("The VM is not powered on")
    end
  end

  POWER_STATES = {
    "running"   => "on",
    "stopped"   => "off",
    "paused"    => "paused",
    "suspended" => "suspended"
  }.freeze

  def self.calculate_power_state(raw_power_state)
    POWER_STATES[raw_power_state] || super
  end

  def vm_path
    "/nodes/#{host.ems_ref}/qemu/#{ems_ref}"
  end

  def raw_fetch_logs(options = {})
    lines = options.kind_of?(Hash) ? (options[:lines] || options["lines"] || 200) : options
    safe_lines = lines.to_i.clamp(1, 2000)
    cmd = "journalctl -n #{safe_lines} --no-pager 2>/dev/null || " \
          "tail -n #{safe_lines} /var/log/syslog /var/log/messages 2>/dev/null"

    with_provider_connection do |connection|
      exec_data = connection.request(:post, "#{vm_path}/agent/exec", {}, {:command => "/bin/sh -c #{Shellwords.escape(cmd)}"})
      pid = exec_data&.dig("pid")
      raise MiqException::MiqVmError, _("Guest agent unavailable (ensure VM is running and QEMU Guest Agent is enabled)") unless pid

      12.times do
        sleep(0.5)
        status = connection.request(:get, "#{vm_path}/agent/exec-status", {:pid => pid}) || {}
        return status["out-data"].presence || status["err-data"].to_s if status["exited"] == 1
      end

      raise MiqException::MiqVmError, _("Timed out waiting for QEMU Guest Agent response")
    end
  end
end
