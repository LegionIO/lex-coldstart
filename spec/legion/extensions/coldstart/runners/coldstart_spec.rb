# frozen_string_literal: true

require 'legion/extensions/coldstart/client'

RSpec.describe Legion::Extensions::Coldstart::Runners::Coldstart do
  let(:client) { Legion::Extensions::Coldstart::Client.new }

  before { Legion::Extensions::Coldstart::Helpers::Bootstrap.reset! }

  describe '#begin_imprint' do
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
    it 'increments observation count' do
      client.begin_imprint
      result = client.record_observation
      expect(result[:observation_count]).to eq(1)
    end

    it 'returns the unique count assigned to each concurrent observation' do
      client.begin_imprint
      results = Array.new(8) { Thread.new { client.record_observation } }.map(&:value)
      expect(results.map { |result| result[:observation_count] }).to match_array(1..8)
      expect(results).to all(include(success: true))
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
