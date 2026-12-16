class ManageIQ::Providers::Proxmox::InfraManager::Vm::FetchLogsJob < Job
  MAX_POLL_ATTEMPTS = 15
  POLL_INTERVAL     = 1.second

  def load_transitions
    self.state ||= "initializing"
    {
      :initializing => {"initializing"     => "waiting_to_start"},
      :start        => {"waiting_to_start" => "polling"},
      :poll         => {"polling"          => "polling"},
      :finish       => {"*"                => "finished"},
      :abort_job    => {"*"                => "finished"}
    }
  end

  def initializing
    queue_signal(:start, :role => "ems_operations", :queue_name => queue_name)
  end

  def start
    vm = target_entity
    return signal(:abort, "VM not found", "error") unless vm

    update!(:started_on => Time.now.utc, :message => "Starting QEMU Guest Agent log fetch")

    lines = options.fetch(:lines, 200).to_i
    cmd   = "journalctl -n #{lines} --no-pager 2>/dev/null || tail -n #{lines} /var/log/syslog /var/log/messages 2>/dev/null"

    exec_res = vm.with_provider_connection do |client|
      client.post("#{vm.vm_path}/agent/exec", :command => ["sh", "-c", cmd])
    end

    pid = exec_res&.dig("data", "pid")
    return signal(:abort, "Failed to start guest agent command", "error") unless pid

    context[:pid]      = pid
    context[:attempts] = 0
    save!

    queue_signal(:poll, :role => "ems_operations", :queue_name => queue_name, :deliver_on => POLL_INTERVAL.from_now.utc)
  rescue => err
    signal(:abort, err.message, "error")
  end

  def poll
    vm = target_entity
    return signal(:abort, "VM not found", "error") unless vm

    status_res = vm.with_provider_connection do |client|
      client.get("#{vm.vm_path}/agent/exec-status", :pid => context[:pid])
    end
    status = status_res&.dig("data") || {}

    if status["exited"].to_i == 1
      output = status["out-data"].presence || status["err-data"].to_s
      miq_task&.update!(:task_results => output)
      signal(:finish, "Logs fetched", "ok")
    elsif context[:attempts].to_i < MAX_POLL_ATTEMPTS
      context[:attempts] = context[:attempts].to_i + 1
      save!
      queue_signal(:poll, :role => "ems_operations", :queue_name => queue_name, :deliver_on => POLL_INTERVAL.from_now.utc)
    else
      signal(:abort, "Timed out waiting for QEMU Guest Agent response", "error")
    end
  rescue => err
    signal(:abort, err.message, "error")
  end

  def finish(message = "Logs fetched", status = "ok")
    set_status(message, status)
  end

  def abort_job(message = "Fetch logs aborted", status = "error")
    set_status(message, status)
  end

  private

  def target_entity
    @target_entity ||= target_class.safe_constantize&.find_by(:id => target_id)
  end

  def queue_name
    target_entity&.ext_management_system&.queue_name_for_ems_operations
  end
end
