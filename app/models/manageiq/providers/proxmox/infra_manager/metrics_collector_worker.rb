class ManageIQ::Providers::Proxmox::InfraManager::MetricsCollectorWorker < ::MiqEmsMetricsCollectorWorker
  self.default_queue_name = "proxmox_infra"

  def friendly_name
    @friendly_name ||= "C&U Metrics Collector for ProxmoxInfra"
  end

  def self.settings_name
    :ems_metrics_collector_worker_proxmox_infra
  end
end
