# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart/client'
require 'tmpdir'
require 'digest/sha2'
require 'timeout'

RSpec.describe 'lex-coldstart local persistence' do
  around do |example|
    Dir.mktmpdir do |directory|
      @database_path = File.join(directory, 'coldstart.sqlite3')
      Legion::Data::Local.setup(database: @database_path)
      verify_installation
      require 'legion/extensions/coldstart/local_models/bootstrap_state'
      example.run
    ensure
      Legion::Data::Local.shutdown
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil }
    end
  end

  def verify_installation
    Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
  end

  def fresh_bootstrap
    Legion::Extensions::Coldstart::Helpers::Bootstrap.new
  end

  def fail_next_state_write
    # Fail the real named model write after any receipt was inserted.
    writes = 0
    allow(Legion::Data::Model::Local::Coldstart::BootstrapState).to receive(:write_state).and_wrap_original do |original, **args|
      writes += 1
      raise Sequel::DatabaseError, 'write failed' if writes == 1

      original.call(**args)
    end
  end

  describe 'accepted installation receipts' do
    let(:bootstrap) { fresh_bootstrap }
    let(:event) { Digest::SHA256.hexdigest('confirmed occurrence') }

    it 'reports a new observation and distinguishes a duplicate without new count evidence' do
      Dir.mktmpdir do |directory|
        log_path = File.join(directory, 'coldstart.log')
        Legion::Logging.setup(level: 'debug', format: :text, async: false, log_file: log_path, log_stdout: false, color: false)
        2.times { bootstrap.accept_observation(event_id: event) }
        output = File.read(log_path)
        expect(output).to include('recorded=true observations=1 elapsed_ms=')
        expect(output).to include('recorded=false duplicate=true')
      ensure
        Legion::Logging.setup(level: 'fatal', format: :text, async: false, log_file: File::NULL, log_stdout: false, color: false)
      end
    end

    it 'retains a confirmed observation arriving before Once and deduplicates across restarts' do
      expect(bootstrap.accept_observation(event_id: event)).to eq(success: true, recorded: true, duplicate: false, observation_count: 1)
      expect(bootstrap.started_at).to be_nil
      bootstrap.begin_imprint
      started = bootstrap.started_at
      expect(bootstrap.accept_observation(event_id: event)).to eq(success: true, recorded: false, duplicate: true)
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: @database_path)
      verify_installation
      restored = fresh_bootstrap
      expect(restored.begin_imprint).to include(observation_count: 1, calibration_state: :imprinting)
      expect(restored.started_at).to eq(started)
      expect(restored.accept_observation(event_id: event)).to eq(success: true, recorded: false, duplicate: true)
      receipts = Legion::Data::Model::Local::Coldstart::Receipt.on.all
      expect(receipts).to eq([{ event_id: event }])
    end

    it 'retains an inserted receipt and reports the actual failed count update without retry' do
      bootstrap.begin_imprint
      states = Legion::Data::Model::Local::Coldstart::BootstrapState
      allow(states).to receive(:increment_observation) do
        # Exercise a real SQLite update failure on the synthetic named owner.
        states.on.where(id: 1).update(unavailable_count_column: 1)
      end
      expect(bootstrap.accept_observation(event_id: event)).to include(
        success: false, complete: false, recorded: true, failed_operation: :count, event_id: event, observation_count: nil
      )
      expect(states.on.first[:observation_count]).to eq(0)
      expect(Legion::Data::Model::Local::Coldstart::Receipt.on.first(event_id: event)).to eq(event_id: event)
      expect(states).not_to receive(:increment_observation)
      expect(bootstrap.accept_observation(event_id: event)).to eq(success: true, recorded: false, duplicate: true)
      expect(states.on.first[:observation_count]).to eq(0)
    end

    it 'reports an actual receipt insert failure without attempting the count update' do
      bootstrap.begin_imprint
      require 'legion/extensions/coldstart/local_models/receipt'
      receipts = Legion::Data::Model::Local::Coldstart::Receipt
      allow(receipts).to receive(:record) do
        receipts.on.insert(event_id: nil)
      end
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState).not_to receive(:increment_observation)
      expect(bootstrap.accept_observation(event_id: event)).to include(
        success: false, complete: false, recorded: nil, failed_operation: :receipt, event_id: event, observation_count: nil
      )
      expect(bootstrap.observation_count).to eq(0)
      expect(receipts.on.all).to be_empty
    end

    it 'does not roll back a confirmed observation on duplicate concurrent delivery' do
      bootstrap.begin_imprint
      results = Array.new(8) { Thread.new { bootstrap.accept_observation(event_id: event) } }.map(&:value)
      expect(results.count { |result| result[:recorded] }).to eq(1)
      expect(results).to all(include(success: true))
      expect(results.count { |result| result[:duplicate] }).to eq(7)
      expect(results.select { |result| result[:duplicate] }.any? { |result| result.key?(:observation_count) }).to be(false)
      expect(fresh_bootstrap.observation_count).to eq(1)
    end

    it 'serializes separate state readers without losing accepted occurrences' do
      bootstrap.begin_imprint
      clients = Array.new(6) { Legion::Extensions::Coldstart::Helpers::Bootstrap.new }
      results = clients.each_with_index.map do |client, i|
        Thread.new { client.accept_observation(event_id: Digest::SHA256.hexdigest(i.to_s)) }
      end.map(&:value)
      expect(results.map { |result| result[:observation_count] }).to match_array(1..6)
      expect(clients.map(&:observation_count)).to eq([6] * 6)
    end

    it 'rejects malformed identifiers and disabled operation before inserting a row' do
      [nil, 'human text', 'x' * 64, 'a' * 65, :unknown].each do |id|
        expect { bootstrap.accept_observation(event_id: id) }.to raise_error(ArgumentError)
      end
      Legion::Settings.with_overlay(extensions: { coldstart: { enabled: false } }) do
        expect(bootstrap.accept_observation(event_id: event)).to eq(success: false, recorded: false, reason: :disabled)
      end
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.all).to be_empty
    end

    it 'preserves history but refuses stale readiness and never resets on a failed policy check' do
      states = Legion::Data::Model::Local::Coldstart::BootstrapState
      states.on.insert(id: 1, started_at_i: 1, observation_count: 120, firmware_loaded: true, calibration_state: 'calibrated')
      row = states.on.first
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: false, privacy: true } }
      expect(bootstrap.progress).to include(scope: :installation, firmware_loaded: false, observation_count: 120, current_layer: :firmware)
      expect(bootstrap.begin_imprint(force: true)).to include(reason: :firmware_unavailable, observation_count: 120)
      expect(states.on.first).to eq(row)
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
      expect(bootstrap.begin_imprint).to include(firmware_loaded: true, current_layer: :continuous_learning)
      expect(states.on.first).to eq(row)
    end

    it 'cannot acknowledge an accepted observation without a local database' do
      Legion::Data::Local.shutdown
      expect(fresh_bootstrap.accept_observation(event_id: event)).to eq(success: false, recorded: false, reason: :storage_unavailable)
    end

    it 'rejects retained in-memory state after a local database connects' do
      Legion::Data::Local.shutdown
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
      stale = fresh_bootstrap
      stale.begin_imprint
      stale.record_observation

      Legion::Data::Local.setup(database: @database_path)
      verify_installation
      expect { stale.progress }.to raise_error(Sequel::DatabaseError, /storage mode changed/)
      expect { stale.firmware_loaded }.to raise_error(Sequel::DatabaseError, /storage mode changed/)
      expect(fresh_bootstrap.progress).to include(started: false, observation_count: 0, firmware_loaded: false)
    end

    it 'does not publish an in-memory restart after verifier withdrawal' do
      Legion::Data::Local.shutdown
      Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { { containment: true, authority: true, privacy: true } }
      bootstrap = fresh_bootstrap
      started_at = Time.utc(2026, 4, 2, 12)
      allow(Time).to receive(:now).and_return(started_at)
      bootstrap.begin_imprint
      bootstrap.record_observation

      entered_window = Queue.new
      release_window = Queue.new
      paused = false
      allow(bootstrap).to receive(:window).and_wrap_original do |original, state|
        unless paused
          paused = true
          entered_window << true
          release_window.pop
        end
        original.call(state)
      end

      worker = Thread.new { bootstrap.begin_imprint(force: true) }
      Timeout.timeout(5) do
        entered_window.pop
        Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil }
        release_window << true
        expect(worker.value).to include(reason: :firmware_unavailable, started: true, observation_count: 1)
      end

      expect(bootstrap.started_at).to eq(started_at)
      expect(bootstrap.observation_count).to eq(1)
    ensure
      release_window << true
      worker&.join(5)
    end

    it 'clears verification at the explicit owner lifecycle entry before replacing local storage' do
      bootstrap.begin_imprint
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: File.join(File.dirname(@database_path), 'new.sqlite3'))
      expect(fresh_bootstrap.begin_imprint).to include(reason: :firmware_unavailable, observation_count: 0)
      verify_installation
      expect(fresh_bootstrap.begin_imprint).to include(started: true, firmware_loaded: true)
    end

    it 'does not overwrite a damaged installation or accept input against it' do
      rows = Legion::Data::Model::Local::Coldstart::BootstrapState
      rows.on.insert(id: 1, observation_count: -1)
      expect { bootstrap.begin_imprint }.to raise_error(Sequel::DatabaseError, /invalid installation state/)
      expect(bootstrap.accept_observation(event_id: event)).to include(success: false, recorded: true, failed_operation: :state)
      expect(rows.on.first[:observation_count]).to eq(-1)
    end
  end

  describe 'save and load round-trip' do
    it 'preserves an actual write but withholds readiness if the owner withdraws before acknowledgment' do
      client = Legion::Extensions::Coldstart::Client.new
      changing = Queue.new
      resume = Queue.new
      state = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance
      allow(state).to receive(:save).and_wrap_original do |write, proposed, **options|
        written = write.call(proposed, **options)
        changing << true
        resume.pop
        written
      end
      worker = Thread.new { client.begin_imprint }
      Timeout.timeout(5) do
        changing.pop
        Legion::Extensions::Coldstart::Helpers::Bootstrap.verify_with { nil }
        resume << true
        expect(worker.value).to include(success: false, started: true, firmware_loaded: false)
      end
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.first).to include(firmware_loaded: true)
      verify_installation
      expect(fresh_bootstrap.begin_imprint).to include(started: true, firmware_loaded: true)
    ensure
      resume << true
      worker&.join(5)
    end

    it 'keeps distinct local databases separate when a client survives a reconnect' do
      fresh_bootstrap
      client = Legion::Extensions::Coldstart::Client.new
      client.begin_imprint
      client.record_observation
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: File.join(File.dirname(@database_path), 'another.sqlite3'))
      expect(client.coldstart_progress).to include(observation_count: 0, current_layer: :firmware)
      expect(client.begin_imprint).to include(success: false, reason: :firmware_unavailable)
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.all).to be_empty
      verify_installation
      client.begin_imprint
      2.times { client.record_observation }
      expect(client.coldstart_progress).to include(observation_count: 2, firmware_loaded: true)
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: @database_path)
      expect(client.coldstart_progress).to include(firmware_loaded: false, observation_count: 1, current_layer: :firmware)
      verify_installation
      expect(client.coldstart_progress).to include(observation_count: 1, current_layer: :imprint_window)
    end

    it 'persists firmware_loaded after load_firmware' do
      b = fresh_bootstrap
      b.load_firmware
      b2 = fresh_bootstrap
      expect(b2.firmware_loaded).to be true
    end

    it 'persists observation_count after record_observation calls' do
      b = fresh_bootstrap
      b.begin_imprint
      3.times { b.record_observation }
      b2 = fresh_bootstrap
      expect(b2.observation_count).to eq(3)
    end

    it 'persists calibration_state as a symbol' do
      b = fresh_bootstrap
      b.begin_imprint
      b2 = fresh_bootstrap
      expect(b2.calibration_state).to eq(:imprinting)
    end
  end

  describe 'changing the imprint window across restarts' do
    let(:configuration) { { imprint_entropy_baseline: 2, imprint_ramp_length: 2, imprint_max_multiplier: 2.0 } }

    around do |example|
      Legion::Settings.with_overlay(extensions: { coldstart: configuration }) { example.run }
    end

    it 'reinterprets stored counts without rewriting evidence or changing the firmware phase' do
      bootstrap = fresh_bootstrap
      expect(bootstrap.current_layer).to eq(:firmware)
      bootstrap.load_firmware
      bootstrap.begin_imprint
      3.times { bootstrap.record_observation }
      expect(bootstrap.progress).to include(calibration_state: :consolidating, current_multiplier: 1.5, imprint_progress: 0.75)
      row = Legion::Data::Model::Local::Coldstart::BootstrapState.on.first
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: @database_path)
      verify_installation
      configuration[:imprint_entropy_baseline] = 4
      restored = fresh_bootstrap
      expect(restored.progress).to include(calibration_state: :imprinting, current_multiplier: 2.0, imprint_progress: 0.5,
                                           firmware_loaded: true, observation_count: 3)
      configuration[:imprint_entropy_baseline] = 1
      expect(restored.progress).to include(calibration_state: :calibrated, current_layer: :continuous_learning, current_multiplier: 1.0)
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.first).to eq(row)
      expect(Legion::Extensions::Coldstart::Helpers::Imprint.initiative_uncertainty(imprint: {})).to eq(1.0)
    end

    it 'rejects an invalid runner request before changing firmware or writing the first row' do
      bootstrap = fresh_bootstrap
      configuration[:imprint_ramp_length] = 0
      client = Legion::Extensions::Coldstart::Client.new
      expect { client.begin_imprint(force: true) }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect(bootstrap.firmware_loaded).to be(false)
      expect(bootstrap.started_at).to be_nil
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.first).to be_nil
    end

    it 'does not report or retain an observation if its write fails' do
      bootstrap = fresh_bootstrap
      bootstrap.begin_imprint
      fail_next_state_write
      expect { bootstrap.record_observation }.to raise_error(Sequel::DatabaseError, 'write failed')
      expect(bootstrap.observation_count).to eq(0)
    end

    it 'does not count or reset observations with invalid settings' do
      bootstrap = fresh_bootstrap
      bootstrap.begin_imprint
      bootstrap.record_observation
      row = Legion::Data::Model::Local::Coldstart::BootstrapState.on.first
      configuration[:imprint_ramp_length] = 0
      expect { bootstrap.record_observation }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect { bootstrap.begin_imprint(force: true) }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect(bootstrap.observation_count).to eq(1)
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on.first).to eq(row)
    end
  end

  describe 'started_at preservation (imprint window survives restarts)' do
    it 'restores started_at so the window continues from the original time' do
      b = fresh_bootstrap
      b.begin_imprint
      original_started_at = b.started_at

      b2 = fresh_bootstrap
      expect(b2.started_at).not_to be_nil
      expect(b2.started_at.to_i).to be_within(1).of(original_started_at.to_i)
    end

    it 'reports imprint still active after reload when under baseline' do
      b = fresh_bootstrap
      b.begin_imprint
      b2 = fresh_bootstrap
      expect(b2.imprint_active?).to be true
    end

    it 'does not reset started_at to nil on second boot' do
      b = fresh_bootstrap
      b.begin_imprint
      b2 = fresh_bootstrap
      expect(b2.started_at).not_to be_nil
    end

    context 'with an existing imprint window' do
      let(:started_at) { Time.utc(2026, 4, 2, 12) }
      let(:bootstrap) { fresh_bootstrap }

      before do
        # Verification and logging may also read the clock during either operation.
        allow(Time).to receive(:now).and_return(started_at)
        bootstrap.begin_imprint
        bootstrap.record_observation
        expect(bootstrap.started_at).to eq(started_at)
        expect(bootstrap.observation_count).to eq(1)
      end

      it 'preserves the start and the observation when called again without force' do
        allow(Time).to receive(:now).and_return(started_at + 60)
        bootstrap.begin_imprint

        restored = fresh_bootstrap
        expect(restored.started_at).to eq(started_at)
        expect(restored.observation_count).to eq(1)
      end

      it 'persists the time of a forced restart and resets the count' do
        restarted_at = started_at + 60
        allow(Time).to receive(:now).and_return(restarted_at)
        bootstrap.begin_imprint(force: true)

        restored = fresh_bootstrap
        expect(restored.started_at).to eq(restarted_at)
        expect(restored.observation_count).to eq(0)
      end

      it 'resets the count even when both starts fall within one stored second' do
        allow(Time).to receive(:now).and_return(started_at + 0.5)
        bootstrap.begin_imprint(force: true)

        restored = fresh_bootstrap
        expect(restored.started_at).to eq(started_at)
        expect(restored.observation_count).to eq(0)
      end
    end
  end

  describe 'calibration_state symbol round-trip' do
    %i[not_started imprinting consolidating calibrated].each do |state|
      it "persists and restores :#{state}" do
        fresh_bootstrap
        Legion::Data::Model::Local::Coldstart::BootstrapState.on.where(id: 1).delete
        Legion::Data::Model::Local::Coldstart::BootstrapState.on.insert(
          id:                1,
          started_at_i:      nil,
          observation_count: 0,
          firmware_loaded:   false,
          calibration_state: state.to_s
        )
        b2 = fresh_bootstrap
        expect(b2.calibration_state).to eq(state)
      end
    end
  end

  describe 'graceful no-op when Local is not connected' do
    before { Legion::Data::Local.shutdown }

    it 'does not raise on begin_imprint' do
      expect { fresh_bootstrap.begin_imprint }.not_to raise_error
    end

    it 'does not raise on load_firmware' do
      expect { fresh_bootstrap.load_firmware }.not_to raise_error
    end

    it 'does not raise on record_observation' do
      b = fresh_bootstrap
      b.begin_imprint
      expect { b.record_observation }.not_to raise_error
    end

    it 'leaves state at defaults when nothing is persisted' do
      b = fresh_bootstrap
      expect(b.started_at).to be_nil
      expect(b.observation_count).to eq(0)
      expect(b.firmware_loaded).to be false
      expect(b.calibration_state).to eq(:not_started)
    end
  end
end
