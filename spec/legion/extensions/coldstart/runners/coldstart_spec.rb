# frozen_string_literal: true

require 'legion/extensions/coldstart/client'

RSpec.describe Legion::Extensions::Coldstart::Runners::Coldstart do
  let(:client) { Legion::Extensions::Coldstart::Client.new }

  before do
    Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
    Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
  end

  after { Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil } }

  describe '#begin_imprint' do
    it 'does not take a reset or a policy assertion from the job payload' do
      client.begin_imprint
      client.record_observation
      expect(described_class.begin_imprint(force: true)).to include(success: true, observation_count: 1)
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil }
      expect(described_class.begin_imprint(firmware_loaded: true, load_firmware: true)).to include(
        success: false, firmware_loaded: false, reason: :firmware_unavailable, observation_count: 1
      )
    end

    it 'keeps installation details, manual observations and file access off generic surfaces' do
      expect(Legion::Extensions::Coldstart.remote_invocable?).to be(false)
      expect(Legion::Extensions::Coldstart.mcp_tools?).to be(false)
      expect(Legion::Extensions::Coldstart.mcp_tools_deferred?).to be(false)
      expect(described_class.skip_routes).to match_array(%i[begin_imprint coldstart_progress current_multiplier imprint_active?])
      expect(described_class.methods(false)).to be_empty
      expect(described_class).not_to respond_to(:record_observation, :accept_observation, :verify_with)
      expect(Legion::Extensions::Coldstart::Runners::Ingest).not_to respond_to(:preview_ingest, :ingest_file, :ingest_directory)
    end

    it 'starts the imprint window' do
      result = client.begin_imprint
      expect(result[:started]).to be true
      expect(result[:multiplier]).to eq(3.0)
    end

    it 'retains observations when beginning the same window again' do
      client.begin_imprint
      client.record_observation
      expect(client.begin_imprint).to include(success: true, observation_count: 1)
    end

    it 'supports force restart' do
      client.begin_imprint
      5.times { client.record_observation }
      result = client.begin_imprint(force: true)
      expect(result[:started]).to be true
      expect(result[:observation_count]).to eq(0)
    end
  end

  describe '#record_observation' do
    it 'permits manual counting only for an explicitly started, verified installation' do
      expect(client.record_observation).to include(success: false, observation_count: 0)
      client.begin_imprint
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil }
      expect(client.record_observation).to include(success: false, observation_count: 0)
    end

    it 'increments observation count' do
      client.begin_imprint
      result = client.record_observation
      expect(result[:observation_count]).to eq(1)
    end

    it 'reports single-attempt contention without silently losing a successful manual observation' do
      client.begin_imprint
      bootstrap = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance
      allow(bootstrap).to receive(:window).and_wrap_original do |window, state|
        Thread.pass
        window.call(state)
      end
      results = Array.new(8) { Thread.new { client.record_observation } }.map(&:value)
      accepted = results.select { |result| result[:success] }
      expect(accepted.map { |result| result[:observation_count] }).to match_array(1..accepted.size)
      expect(results.reject { |result| result[:success] }).to all(include(reason: :state_changed))
      expect(client.coldstart_progress[:observation_count]).to eq(accepted.size)
    end

    it 'transitions calibration state to consolidating at baseline threshold' do
      client.begin_imprint
      50.times { client.record_observation }
      result = client.record_observation
      expect(result[:calibration_state]).to eq(:consolidating)
    end

    it 'returns current multiplier that ramps down after baseline' do
      client.begin_imprint
      51.times { client.record_observation }
      result = client.current_multiplier
      expect(result[:multiplier]).to be < 3.0
      expect(result[:multiplier]).to be > 1.0
    end
  end

  describe '#coldstart_progress' do
    it 'rechecks all controls and will not accept a persisted or client-supplied readiness bit' do
      client.begin_imprint
      checks = { containment: true, authority: true, privacy: true }
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { checks }
      checks.each_key do |kind|
        checks[kind] = 'true'
        expect(client.coldstart_progress).to include(
          scope: :installation, firmware_loaded: false, imprint_active: false, current_multiplier: 1.0,
          firmware_checks: checks.merge(kind => false), current_layer: :firmware
        )
        checks[kind] = true
        expect(client.coldstart_progress[:firmware_loaded]).to be(true)
      end
      expect { Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with(privacy: true) }.to raise_error(ArgumentError)
    end

    it 'remains unverified when checks are absent or missing a control' do
      [nil, {}, Hash.new(true), { containment: true, authority: true }].each do |checks|
        Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { checks }
        expect(client.begin_imprint).to include(
          success: false, started: false, reason: :firmware_unavailable, current_layer: :firmware
        )
        expect(client.coldstart_progress).to include(firmware_loaded: false, observation_count: 0, imprint_progress: 0.0)
      end
    end

    it 'refuses a disabled installation even if supplied checks pass' do
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { raise 'disabled policy ran' }
      Legion::Settings.with_overlay(extensions: { coldstart: { enabled: false } }) do
        expect(client.begin_imprint).to include(success: false, started: false, reason: :disabled)
        expect(client.coldstart_progress[:firmware_loaded]).to be(false)
      end
    end

    it 'will not publish a verified status after control ownership has changed' do
      bootstrap = Legion::Extensions::Coldstart::Helpers::Bootstrap
      bootstrap.verify_with do
        bootstrap.verify_with { nil }
        { containment: true, authority: true, privacy: true }
      end
      expect(client.begin_imprint).to include(success: false, started: false, firmware_loaded: false)
    end

    it 'reports a runtime check failure through the native exception helper and fails closed' do
      bootstrap = Legion::Extensions::Coldstart::Helpers::Bootstrap
      events = []
      Legion::Logging.exception_writer = ->(event, **) { events << event }
      client.begin_imprint
      bootstrap.verify_with { raise IOError, 'control unavailable' }
      expect(client.coldstart_progress).to include(firmware_loaded: false, current_layer: :firmware, current_multiplier: 1.0)
      expect(events).to include(include(exception_class: 'IOError', message: 'control unavailable'))
    ensure
      Legion::Logging.exception_writer = ->(_event, **) {}
    end

    it 'reports progress' do
      client.begin_imprint
      result = client.coldstart_progress
      expect(result[:firmware_loaded]).to be true
      expect(result[:imprint_active]).to be true
      expect(result[:current_layer]).to eq(:imprint_window)
    end
  end

  describe '#imprint_active?' do
    it 'returns false before begin' do
      result = client.imprint_active?
      expect(result[:active]).to be false
    end

    it 'returns true after begin' do
      client.begin_imprint
      result = client.imprint_active?
      expect(result[:active]).to be true
    end

    it 'returns false after full observation ramp completes' do
      client.begin_imprint
      100.times { client.record_observation }
      result = client.imprint_active?
      expect(result[:active]).to be false
    end
  end

  describe '#current_multiplier' do
    it 'returns 1.0 when not imprinting' do
      result = client.current_multiplier
      expect(result[:multiplier]).to eq(1.0)
    end

    it 'returns 3.0 at start of imprint' do
      client.begin_imprint
      result = client.current_multiplier
      expect(result[:multiplier]).to eq(3.0)
    end

    it 'ramps from 3.0 to 1.0 over the tail' do
      client.begin_imprint
      75.times { client.record_observation }
      mid_result = client.current_multiplier
      expect(mid_result[:multiplier]).to be < 3.0
      expect(mid_result[:multiplier]).to be > 1.0

      25.times { client.record_observation }
      end_result = client.current_multiplier
      expect(end_result[:multiplier]).to eq(1.0)
    end
  end
end
