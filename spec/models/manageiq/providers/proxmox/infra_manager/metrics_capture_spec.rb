describe ManageIQ::Providers::Proxmox::InfraManager::MetricsCapture do
  let(:capture) { described_class.new(host) }

  let(:ems) { FactoryBot.create(:ems_proxmox) }
  let(:vm) { FactoryBot.create(:vm_proxmox, :ems_ref => "100", :ext_management_system => ems, :host => host) }
  let(:host) { FactoryBot.create(:host_proxmox, :ems_ref => "node1", :ext_management_system => ems) }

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

    it "calculates all host metrics" do
      allow(capture).to(receive(:fetch_rrd_data).and_return([rrd_data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)
      timestamp = start_time.iso8601

      expect(values[timestamp]["cpu_usage_rate_average"]).to(eq(50.0))
      expect(values[timestamp]["mem_usage_absolute_average"]).to(eq(50.0))
      expect(values[timestamp]["disk_usage_rate_average"]).to(eq(3.0))
      expect(values[timestamp]["net_usage_rate_average"]).to(eq(6.0))
      expect(values[timestamp]["mem_swapped_absolute_average"]).to(eq(1.0))
    end

    it "calculates memory usage for a VM" do
      vm_data = rrd_data.merge("mem" => 2_147_483_648)

      vm_capture = described_class.new(vm)
      vm_capture.instance_variable_set(:@perf_target, vm)
      allow(vm_capture).to(receive(:fetch_rrd_data).and_return([vm_data]))

      _counters, values = vm_capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["mem_usage_absolute_average"]).to(eq(50.0))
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

      expect(values[start_time.iso8601]["cpu_usage_rate_average"]).to(eq(50.0))
    end

    it "skips records with invalid timestamps" do
      invalid_record = rrd_data.merge("time" => "invalid")

      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          [invalid_record, rrd_data]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["cpu_usage_rate_average"]).to(eq(50.0))
    end

    it "skips records outside the requested time range" do
      earlier = rrd_data.merge("time" => (start_time - 1.minute).to_i)
      later = rrd_data.merge("time" => (end_time + 1.minute).to_i)

      allow(capture).to(receive(:fetch_rrd_data).and_return(
                          [earlier, rrd_data, later]
                        ))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["cpu_usage_rate_average"]).to(eq(50.0))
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

      expect(values[start_time.iso8601]["cpu_usage_rate_average"]).to(eq(50.0))
      expect(values[(start_time + 1.minute).iso8601]["cpu_usage_rate_average"]).to(eq(75.0))
    end

    it "does not include metrics with missing values" do
      incomplete_data = rrd_data.merge(
        "cpu"     => nil,
        "memused" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([incomplete_data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]).not_to(have_key("cpu_usage_rate_average"))
      expect(values[start_time.iso8601]).not_to(have_key("mem_usage_absolute_average"))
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

        expect(values[start_time.iso8601]).not_to(have_key("cpu_usage_rate_average"))
        expect(values[start_time.iso8601]).not_to(have_key("mem_usage_absolute_average"))
        expect(values[start_time.iso8601]).not_to(have_key("disk_usage_rate_average"))
      end.not_to(raise_error)
    end

    it "calculates disk usage when only one value is available" do
      data = rrd_data.merge(
        "diskread"  => 2048,
        "diskwrite" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["disk_usage_rate_average"]).to(eq(2.0))
    end

    it "skips disk usage when both values are missing" do
      data = rrd_data.merge(
        "diskread"  => nil,
        "diskwrite" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]).not_to(have_key("disk_usage_rate_average"))
    end

    it "calculates network usage when only netin is available" do
      data = rrd_data.merge("netout" => nil)

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["net_usage_rate_average"]).to(eq(4.0))
    end

    it "calculates network usage when only netout is available" do
      data = rrd_data.merge("netin" => nil)

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]["net_usage_rate_average"]).to(eq(2.0))
    end

    it "skips network usage when both values are missing" do
      data = rrd_data.merge(
        "netin"  => nil,
        "netout" => nil
      )

      allow(capture).to(receive(:fetch_rrd_data).and_return([data]))

      _counters, values = capture.perf_capture_data(start_time, end_time)

      expect(values[start_time.iso8601]).not_to(have_key("net_usage_rate_average"))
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
    it "requests RRD data for a host" do
      capture.instance_variable_set(:@perf_target, host)

      connection = double("Connection")

      expect(host).to(receive(:with_provider_connection).and_yield(connection))

      expect(connection).to(receive(:request).with(
        :get,
        "/nodes/node1/rrddata",
        {:timeframe => "hour", :cf => "AVERAGE"}
      ).and_return([]))

      capture.fetch_rrd_data
    end

    it "requests RRD data for a VM" do
      vm_capture = described_class.new(vm)
      vm_capture.instance_variable_set(:@perf_target, vm)

      connection = double("Connection")

      expect(vm).to(receive(:with_provider_connection).and_yield(connection))

      expect(connection).to(receive(:request).with(
        :get,
        "/nodes/node1/qemu/100/rrddata",
        {:timeframe => "hour", :cf => "AVERAGE"}
      ).and_return([]))

      vm_capture.fetch_rrd_data
    end
  end

  describe "#perf_collect_metrics" do
    let(:collector) { described_class.new(host) }

    it "groups metrics by timestamp and capture target" do
      timestamp = start_time.iso8601

      expect(collector).to(receive(:perf_capture_data).with(start_time, end_time)
        .and_return([
                      described_class::COUNTERS,
                      {
                        timestamp => {
                          "cpu_usage_rate_average"     => 50.0,
                          "mem_usage_absolute_average" => 50.0
                        }
                      }
                    ]))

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
