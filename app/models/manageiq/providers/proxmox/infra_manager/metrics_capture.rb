class ManageIQ::Providers::Proxmox::InfraManager::MetricsCapture < ManageIQ::Providers::InfraManager::MetricsCapture
  COUNTERS = {
    "cpu_usage_rate_average"       => {
      :counter_key           => "cpu_usage_rate_average",
      :instance              => "",
      :capture_interval      => "60",
      :precision             => 1,
      :rollup                => "average",
      :unit_key              => "percent",
      :capture_interval_name => "realtime"
    },
    "mem_usage_absolute_average"   => {
      :counter_key           => "mem_usage_absolute_average",
      :instance              => "",
      :capture_interval      => "60",
      :precision             => 1,
      :rollup                => "average",
      :unit_key              => "percent",
      :capture_interval_name => "realtime"
    },
    "disk_usage_rate_average"      => {
      :counter_key           => "disk_usage_rate_average",
      :instance              => "",
      :capture_interval      => "60",
      :precision             => 1,
      :rollup                => "average",
      :unit_key              => "kilobytespersecond",
      :capture_interval_name => "realtime"
    },
    "net_usage_rate_average"       => {
      :counter_key           => "net_usage_rate_average",
      :instance              => "",
      :capture_interval      => "60",
      :precision             => 1,
      :rollup                => "average",
      :unit_key              => "kilobytespersecond",
      :capture_interval_name => "realtime"
    },
    "mem_swapped_absolute_average" => {
      :counter_key           => "mem_swapped_absolute_average",
      :instance              => "",
      :capture_interval      => "60",
      :precision             => 1,
      :rollup                => "average",
      :unit_key              => "megabytes",
      :capture_interval_name => "realtime"
    }
  }.freeze

  def perf_capture_data(start_time, end_time)
    counter_id_ts = {}
    response = fetch_rrd_data
    return if response.nil?
    response.each do |field|
      next unless field.kind_of?(Hash)

      timestamp = numeric(field["time"])

      next if timestamp.nil?

      ts = Time.at(timestamp).utc
      next if ts < start_time || ts > end_time

      ts = ts.iso8601
      rrd_field(field).compact.each do |counter_key, value|
        counter_id_ts[counter_key] ||= {}
        counter_id_ts[counter_key][ts] = value.round(4)
      end
    end
    [COUNTERS, counter_id_ts]
  end

  def perf_collect_metrics(interval_name, start_time = nil, end_time = nil)
    log_header = "[#{interval_name}] for: [#{target.class.name}], [#{target.id}], [#{target.name}]"

    capture_targets = targets
    end_time ||= Time.current
    end_time = end_time.utc
    start_time ||= end_time - 1.hour
    start_time = start_time.getutc.beginning_of_minute

    _log.debug("#{log_header} start_time: #{start_time}, end_time: #{end_time}")

    begin
      counters_by_id = {}
      values_by_id = {}
      capture_targets.each do |capture_target|
        @perf_target = capture_target
        next if (counters, counter_id_ts = perf_capture_data(start_time, end_time)).nil?

        counter_values_by_ts = {}
        counter_id_ts.each do |counter_key, counter_value_ts|
          counter_value_ts.each do |timestamp, value|
            counter_values_by_ts[timestamp] ||= {}
            counter_values_by_ts[timestamp][counter_key] = value
          end
        end
        counters_by_id[capture_target.ems_ref] = counters
        values_by_id[capture_target.ems_ref] = counter_values_by_ts
      end
      [counters_by_id, values_by_id]
    rescue StandardError => err
      _log.error("#{log_header} Unhandled exception during perf data collection: [#{err}], class: [#{err.class}]")
      _log.error("#{log_header}   Timings at time of error: #{Benchmark.current_realtime.inspect}")
      _log.log_backtrace(err)
      raise
    ensure
      @perf_target = nil
    end
  end

  def fetch_rrd_data
    ems = @perf_target.ext_management_system
    ems.with_provider_connection do |connection|
      connection.request(:get, @perf_target.rrd_path, {:timeframe => "hour", :cf => "AVERAGE"})
    end
  end

  private

  def rrd_field(field)
    {
      "cpu_usage_rate_average"       => numeric(field["cpu"])&.*(100.0),
      "mem_usage_absolute_average"   => memory_absolute_for_target(field),
      "disk_usage_rate_average"      => (diskread = numeric(field["diskread"])
                                         diskwrite = numeric(field["diskwrite"])
                                         ((diskread || 0) + (diskwrite || 0)) / 1024.0 if diskread || diskwrite),
      "net_usage_rate_average"       => (netin = numeric(field["netin"])
                                         netout = numeric(field["netout"])
                                         ((netin || 0) + (netout || 0)) / 1024.0 if netin || netout),
      "mem_swapped_absolute_average" => numeric(field["swapused"])&./(1024.0 * 1024.0)
    }
  end

  def numeric(value)
    Float(value) if value.present?
  rescue ArgumentError, TypeError
    nil
  end

  def memory_absolute_for_target(field)
    used, total = case @perf_target
                  when ManageIQ::Providers::Proxmox::InfraManager::Host
                    [numeric(field["memused"]), numeric(field["memtotal"])]
                  when ManageIQ::Providers::Proxmox::InfraManager::Vm
                    [numeric(field["mem"]), numeric(field["maxmem"])]
                  else
                    raise ArgumentError, "Unsupported metrics target: #{@perf_target.class}"
                  end
    return if used.nil? || total.nil? || total.zero?

    (used / total) * 100.0
  end
end
