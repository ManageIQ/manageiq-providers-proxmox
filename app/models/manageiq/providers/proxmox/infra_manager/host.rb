class ManageIQ::Providers::Proxmox::InfraManager::Host < Host
  supports :capture
  def self.display_name(number = 1)
    n_('Host (Proxmox)', 'Hosts (Proxmox)', number)
  end

  def rrd_path
    "/nodes/#{ems_ref}/rrddata"
  end
end
