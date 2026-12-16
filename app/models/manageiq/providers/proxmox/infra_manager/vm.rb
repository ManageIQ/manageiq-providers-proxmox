class ManageIQ::Providers::Proxmox::InfraManager::Vm < ManageIQ::Providers::InfraManager::Vm
  include Operations
  include Reconfigure
  include RemoteConsole

  supports :fetch_logs do
    if !ext_management_system
      _("The VM is not connected to a Provider")
    elsif power_state != "on"
      _("The VM is not powered on")
    elsif platform != "linux"
      _("Fetch logs is only supported on Linux VMs")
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
    lines = options.fetch(:lines, 200).to_i
    cmd   = "journalctl -n #{lines} --no-pager 2>/dev/null || tail -n #{lines} /var/log/syslog /var/log/messages 2>/dev/null"

    with_provider_connection do |client|
      exec_res = client.post("#{vm_path}/agent/exec", :command => ["sh", "-c", cmd])
      pid      = exec_res&.dig("data", "pid")
      raise MiqException::Error, _("Failed to start guest agent command") unless pid

      status_res = client.get("#{vm_path}/agent/exec-status", :pid => pid)
      status     = status_res&.dig("data") || {}
      status["out-data"].presence || status["err-data"].to_s
    end
  end

  def raw_fetch_logs_queue(userid, options = {})
    job = FetchLogsJob.create_job(
      :name         => "Fetching logs for VM #{name}",
      :userid       => userid,
      :target_class => self.class.name,
      :target_id    => id,
      :zone         => my_zone,
      :options      => options
    )
    job.miq_task.id
  end
end
