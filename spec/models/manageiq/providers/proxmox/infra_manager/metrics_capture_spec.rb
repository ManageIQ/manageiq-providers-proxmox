describe ManageIQ::Providers::Proxmox::InfraManager::MetricsCapture do
  subject(:capture) { described_class.allocate }

  let(:host_class) { ManageIQ::Providers::Proxmox::InfraManager::Host }
  let(:vm_class)   { ManageIQ::Providers::Proxmox::InfraManager::Vm }

  let(:host) do
    host_class.allocate.tap do |obj|
      allow(obj).to(receive(:ems_ref).and_return("node1"))
    end
  end

  let(:vm) do
    vm_class.allocate.tap do |obj|
      allow(obj).to(receive(:ems_ref).and_return("vm/100"))
      allow(obj).to(receive(:host).and_return(host))
      allow(obj).to(receive(:vm_path).and_return("/nodes/node1/qemu/100"))
    end
  end

  let(:start_time) { Time.utc(2025, 1, 1, 0, 0, 0) }
  let(:end_time)   { start_time + 2.minutes }

  let(:rrd_data) do
    {
      "time"      => start_time.to_i,
      "cpu"       => 0.50,
      "memused"   => 536_870_912,
      "memtotal"  => 1_073_741_824,
      "maxmem"    => 4_294_967_296,
      "diskread"  => 2048,
      "diskwrite" => 1024,
      "netin"     => 4096,
      "netout"    => 2048,
      "swapused"  => 1_048_576
    }
  end

  describe "#perf_capture_data" do
    before do
      capture.instance_variable_set(:@perf_target, host)
    end

    it "returns counter definitions and captured values" do
      allow(capture).to(receive(:fetch_rrd_data).and_return([rrd_data]))

      counters, values = capture.perf_capture_data(start_time, end_time)

      expect(counters).to(eq(described_class::COUNTERS))
      expect(values).to(be_a(Hash))
    end

    it "calculates all host metrics" do
      allow(capture).to(receive(:fetch_rrd_data).and_return([rrd_data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)
      timestamp = start_time.iso8601

      expect(values["cpu_usage_rate_average"][timestamp]).to(eq(50.0))
      expect(values["mem_usage_absolute_average"][timestamp]).to(eq(50.0))
      expect(values["disk_usage_rate_average"][timestamp]).to(eq(3.0))
      expect(values["net_usage_rate_average"][timestamp]).to(eq(6.0))
      expect(values["mem_swapped_absolute_average"][timestamp]).to(eq(1.0))
    end

    it "calculates memory usage for a VM" do
      vm_data = rrd_data.merge("mem" => 2_147_483_648)

      capture.instance_variable_set(:@perf_target, vm)
      allow(capture).to(receive(:fetch_rrd_data).and_return([vm_data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["mem_usage_absolute_average"][start_time.iso8601]).to(eq(50))
    end

    it "empty RRD response" do
      allow(capture).to(receive(:fetch_rrd_data).and_return([]))
      expect(capture.perf_capture_data(start_time, end_time)).to(eq([described_class::COUNTERS, {}]))
    end

    it "returns nil when RRD data is nil" do
      allow(capture).to(receive(:fetch_rrd_data).and_return(nil))
      expect(capture.perf_capture_data(start_time, end_time)).to(be_nil)
    end

    it "skips records that are not hashes" do
      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          ["invalid", nil, rrd_data]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["cpu_usage_rate_average"]).to(eq(
                                                    start_time.iso8601 => 50.0
                                                  ))
    end

    it "skips records with invalid or zero timestamps" do
      invalid_record = rrd_data.merge("time" => "invalid")
      zero_timestamp = rrd_data.merge("time" => 0)

      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          [invalid_record, zero_timestamp, rrd_data]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["cpu_usage_rate_average"].keys).to(eq(
                                                         [start_time.iso8601]
                                                       ))
    end

    it "skips records outside the requested time range" do
      earlier = rrd_data.merge("time" => (start_time - 1.minute).to_i)
      later = rrd_data.merge("time" => (end_time + 1.minute).to_i)

      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          [earlier, rrd_data, later]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["cpu_usage_rate_average"].keys).to(eq(
                                                         [start_time.iso8601]
                                                       ))
    end

    it "collects multiple timestamps under the same counter" do
      second_record = rrd_data.merge(
        "time" => (start_time + 1.minute).to_i,
        "cpu"  => 0.75
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          [rrd_data, second_record]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["cpu_usage_rate_average"]).to(eq(
                                                    start_time.iso8601              => 50.0,
                                                    (start_time + 1.minute).iso8601 => 75.0
                                                  ))
    end

    it "does not include metrics with missing values" do
      incomplete_data = rrd_data.merge(
        "cpu"     => nil,
        "memused" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([incomplete_data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values).not_to(have_key("cpu_usage_rate_average"))
      expect(values).not_to(have_key("mem_usage_absolute_average"))
    end

    it "handles invalid numeric values without raising an error" do
      invalid_data = rrd_data.merge(
        "cpu"       => "invalid",
        "diskread"  => "invalid",
        "diskwrite" => "invalid",
        "memused"   => "invalid"
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([invalid_data]))

      expect do
        _counters, values = capture.perf_capture_data(start_time, end_time)

        expect(values).not_to(have_key("cpu_usage_rate_average"))
        expect(values).not_to(have_key("mem_usage_absolute_average"))
        expect(values).not_to(have_key("disk_usage_rate_average"))
      end.not_to(raise_error)
    end

    it "calculates disk usage when only one value is available" do
      data = rrd_data.merge(
        "diskread"  => 2048,
        "diskwrite" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["disk_usage_rate_average"][start_time.iso8601]).to(eq(2.0))
    end

    it "skips disk usage when both values are missing" do
      data = rrd_data.merge(
        "diskread"  => nil,
        "diskwrite" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values).not_to(have_key("disk_usage_rate_average"))
    end

    it "calculates network usage when only netin is available" do
      data = rrd_data.merge("netout" => nil)

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["net_usage_rate_average"][start_time.iso8601]).to(eq(4.0))
    end

    it "calculates network usage when only netout is available" do
      data = rrd_data.merge("netin" => nil)

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values["net_usage_rate_average"][start_time.iso8601]).to(eq(2.0))
    end

    it "skips network usage when both values are missing" do
      data = rrd_data.merge(
        "netin"  => nil,
        "netout" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values).not_to(have_key("net_usage_rate_average"))
    end

    it "raises an error for unsupported metric targets" do
      capture.instance_variable_set(:@perf_target, Object.new)
      allow(capture).to(receive(:fetch_rrd_data).and_return([rrd_data]))

      expect do
        capture.perf_capture_data(start_time, end_time)
      end.to(raise_error(ArgumentError, /Unsupported metrics target/))
    end
  end

  describe "#fetch_rrd_data" do
    let(:ems) { double("EMS") }

    before do
      allow(host).to(receive(:ext_management_system).and_return(ems))
      allow(vm).to(receive(:ext_management_system).and_return(ems))
    end

    it "requests RRD data for a host" do
      capture.instance_variable_set(:@perf_target, host)

      connection = double("Connection")

      expect(ems).to(receive(:with_provider_connection).and_yield(connection))

      expect(connection).to(receive(:request).with(
        :get,
        "/nodes/node1/rrddata",
        {:timeframe => "hour", :cf => "AVERAGE"}
      ).and_return([]))

      capture.fetch_rrd_data
    end

    it "requests RRD data for a VM" do
      capture.instance_variable_set(:@perf_target, vm)

      connection = double("Connection")

      expect(ems).to(receive(:with_provider_connection).and_yield(connection))

      expect(connection).to(receive(:request).with(
        :get,
        "/nodes/node1/qemu/100/rrddata",
        {:timeframe => "hour", :cf => "AVERAGE"}
      ).and_return([]))

      capture.fetch_rrd_data
    end
  end

  describe "#perf_collect_metrics" do
    let(:collector) { described_class.allocate }

    it "groups metrics by timestamp and capture target" do
      allow(host).to(receive(:id).and_return(1))
      allow(host).to(receive(:name).and_return("node1"))

      allow(collector).to(receive(:target).and_return(host))
      allow(collector).to(receive(:targets).and_return([host]))
      allow(collector).to(receive(:_log).and_return(
                            double(:logger, :debug => nil)
                          ))

      timestamp = start_time.iso8601

      allow(collector).to(receive(:perf_capture_data).and_return(
                            [
                              described_class::COUNTERS,
                              {
                                "cpu_usage_rate_average"     => {timestamp => 50.0},
                                "mem_usage_absolute_average" => {timestamp => 50.0}
                              }
                            ]
                          ))

      counters, values = collector.perf_collect_metrics(
        "realtime", start_time, end_time
      )

      expect(counters).to(have_key("node1"))
      expect(values["node1"][timestamp]).to(eq(
                                              "cpu_usage_rate_average"     => 50.0,
                                              "mem_usage_absolute_average" => 50.0
                                            ))

      expect(collector.instance_variable_get(:@perf_target)).to(be_nil)
    end

    it "clears the performance target when collection raises an error" do
      allow(host).to(receive(:id).and_return(1))
      allow(host).to(receive(:name).and_return("node1"))

      allow(collector).to(receive(:target).and_return(host))
      allow(collector).to(receive(:targets).and_return([host]))
      allow(collector).to(receive(:_log).and_return(
                            double(
                              :logger,
                              :debug         => nil,
                              :error         => nil,
                              :log_backtrace => nil
                            )
                          ))

      allow(collector).to(receive(:perf_capture_data).and_raise(
                            ArgumentError, "Invalid metrics"
                          ))

      expect do
        collector.perf_collect_metrics("realtime", start_time, end_time)
      end.to(raise_error(ArgumentError, "Invalid metrics"))

      expect(collector.instance_variable_get(:@perf_target)).to(be_nil)
    end
  end
end
