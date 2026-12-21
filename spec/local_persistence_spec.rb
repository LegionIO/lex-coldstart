# frozen_string_literal: true

require 'spec_helper'
require 'legion/extensions/coldstart/client'
require 'tmpdir'

RSpec.describe 'lex-coldstart local persistence' do
  around do |example|
    Dir.mktmpdir do |directory|
      @database_path = File.join(directory, 'coldstart.sqlite3')
      Legion::Data::Local.setup(database: @database_path)
      require 'legion/extensions/coldstart/local_models/bootstrap_state'
      example.run
    ensure
      Legion::Data::Local.shutdown
      Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
    end
  end

  def fresh_bootstrap
    Legion::Extensions::Coldstart::Helpers::Bootstrap.reset!
    Legion::Extensions::Coldstart::Helpers::Bootstrap.instance
  end

  describe 'save and load round-trip' do
    it 'keeps distinct local databases separate when a client survives a reconnect' do
      fresh_bootstrap
      client = Legion::Extensions::Coldstart::Client.new
      client.begin_imprint
      client.record_observation
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: File.join(File.dirname(@database_path), 'another.sqlite3'))
      expect(client.coldstart_progress).to include(observation_count: 0, current_layer: :firmware)
      client.begin_imprint
      2.times { client.record_observation }
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: @database_path)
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
      row = Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).first
      Legion::Data::Local.shutdown
      Legion::Data::Local.setup(database: @database_path)
      configuration[:imprint_entropy_baseline] = 4
      restored = fresh_bootstrap
      expect(restored.progress).to include(calibration_state: :imprinting, current_multiplier: 2.0, imprint_progress: 0.5,
                                           firmware_loaded: true, observation_count: 3)
      configuration[:imprint_entropy_baseline] = 1
      expect(restored.progress).to include(calibration_state: :calibrated, current_layer: :continuous_learning, current_multiplier: 1.0)
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).first).to eq(row)
      expect(Legion::Extensions::Coldstart::Helpers::Imprint.initiative_uncertainty(imprint: {})).to eq(1.0)
    end

    it 'rejects an invalid runner request before changing firmware or writing the first row' do
      bootstrap = fresh_bootstrap
      configuration[:imprint_ramp_length] = 0
      client = Legion::Extensions::Coldstart::Client.new
      expect { client.begin_imprint(force: true) }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect(bootstrap.firmware_loaded).to be(false)
      expect(bootstrap.started_at).to be_nil
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).first).to be_nil
    end

    it 'does not report or retain an observation if its write fails' do
      bootstrap = fresh_bootstrap
      bootstrap.begin_imprint
      allow(Legion::Data::Model::Local::Coldstart::BootstrapState).to receive(:on).and_raise(Sequel::DatabaseError, 'write failed')
      expect { bootstrap.record_observation }.to raise_error(Sequel::DatabaseError, 'write failed')
      expect(bootstrap.observation_count).to eq(0)
    end

    it 'does not count or reset observations with invalid settings' do
      bootstrap = fresh_bootstrap
      bootstrap.begin_imprint
      bootstrap.record_observation
      row = Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).first
      configuration[:imprint_ramp_length] = 0
      expect { bootstrap.record_observation }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect { bootstrap.begin_imprint(force: true) }.to raise_error(ArgumentError, /imprint_ramp_length/)
      expect(bootstrap.observation_count).to eq(1)
      expect(Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).first).to eq(row)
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

    it 'does not reset started_at when begin_imprint is called again without force' do
      first_time = Time.utc(2026, 4, 2, 12, 0, 0)
      second_time = first_time + 60
      allow(Time).to receive(:now).and_return(first_time, second_time)

      b = fresh_bootstrap
      b.begin_imprint
      original_started_at = b.started_at

      b.begin_imprint

      expect(b.started_at.to_i).to eq(original_started_at.to_i)
    end

    it 'resets started_at when begin_imprint is called with force: true' do
      first_time = Time.utc(2026, 4, 2, 12, 0, 0)
      second_time = first_time + 60
      allow(Time).to receive(:now).and_return(first_time, second_time)

      b = fresh_bootstrap
      b.begin_imprint
      original_started_at = b.started_at

      b.begin_imprint(force: true)

      expect(b.started_at.to_i).to be > original_started_at.to_i
    end
  end

  describe 'calibration_state symbol round-trip' do
    %i[not_started imprinting consolidating calibrated].each do |state|
      it "persists and restores :#{state}" do
        fresh_bootstrap
        Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).where(id: 1).delete
        Legion::Data::Model::Local::Coldstart::BootstrapState.on(database: Legion::Data::Local.connection).insert(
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
