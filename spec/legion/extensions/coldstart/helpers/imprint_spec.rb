# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'

RSpec.describe Legion::Extensions::Coldstart::Helpers::Imprint do
  describe '.relationship' do
    it 'derives age, uncertainty and multiplier from one relationship and one settings snapshot' do
      expect(Legion::Extensions::Coldstart::Helpers::Bootstrap).not_to receive(:instance)
      [0, 1, 50, 75, 100, 105].each do |count|
        report = described_class.relationship(observations_count: count, started_at: Time.at(1))
        stage = described_class.initiative_context(imprint: { observations_count: count })
        expect(report).to include(stage.merge(observations_count: count, active: count < 100))
        expect(report[:multiplier]).to eq(described_class.current_multiplier(started_at: Time.now.utc, observation_count: count))
      end
    end

    it 'distinguishes an empty relationship from a started imprint window' do
      expect(described_class.relationship(observations_count: 0, started_at: nil)).to eq(
        observations_count: 0, active: false, multiplier: 1.0, calibration_state: :not_started, uncertainty: 1.0
      )
      expect(described_class).to receive(:settings).once.and_call_original
      expect(described_class.relationship(observations_count: 0, started_at: Time.at(1))).to include(
        active: true, multiplier: 3.0, calibration_state: :not_started, uncertainty: 1.0
      )
    end

    it 'never grants personal calibration to malformed or missing evidence' do
      [nil, '5', 3.0, -1, false].each do |count|
        expect { described_class.relationship(observations_count: count, started_at: Time.at(1)) }.to raise_error(ArgumentError)
      end
      expect { described_class.relationship(observations_count: 5, started_at: nil) }.to raise_error(ArgumentError)
    end
  end

  it 'shares the progress window while accepting additional context' do
    progress = described_class.imprint_progress(started_at: Time.at(1), observation_count: 42, context: :bootstrap)
    uncertainty = described_class.initiative_uncertainty(imprint: { observations_count: 42 }, context: :relationship)
    expect(progress).to eq(0.42)
    expect(uncertainty).to eq(1.0 - progress)
  end

  it 'keeps legacy bootstrap counts separate from accepted relationship observations' do
    expect(described_class.imprint_progress(started_at: Time.at(1), observation_count: '42')).to eq(0.42)
    expect(described_class.initiative_uncertainty(imprint: { observations_count: '42' })).to eq(1.0)
  end

  context 'with deployment settings' do
    let(:configured) { {} }
    let(:started) { Time.utc(2026, 1, 1) }

    around do |example|
      Legion::Settings.with_overlay(extensions: { coldstart: configured }) { example.run }
    end

    it 'reconstructs each relationship stage without installation state or borrowed calibration' do
      expect(Legion::Extensions::Coldstart::Helpers::Bootstrap).not_to receive(:instance)
      configured.merge!(imprint_entropy_baseline: 2, imprint_ramp_length: 2)
      { 1 => [:imprinting, 0.75], 4 => [:calibrated, 0.0], 2 => [:consolidating, 0.5],
        10 => [:calibrated, 0.0], 1_000_000 => [:calibrated, 0.0] }.each do |count, (state, uncertainty)|
        imprint = { observations_count: count, calibration_state: :calibrated, active: false }.freeze
        expect(described_class.initiative_context(imprint: imprint)).to eq(calibration_state: state, uncertainty: uncertainty)
      end
      [nil, {}, { observations_count: 0 }, { observations_count: '4' }, { observations_count: -1 }].each do |imprint|
        expect(described_class.initiative_context(imprint: imprint)).to eq(calibration_state: :not_started, uncertainty: 1.0)
      end
    end

    it 'uses the same configured window for bootstrap progress and accepted partner observations' do
      configured.merge!(imprint_entropy_baseline: 2, imprint_ramp_length: 3, imprint_max_multiplier: 2.5)
      expect(described_class.current_multiplier(started_at: started, observation_count: 2)).to eq(2.5)
      expect(described_class.current_multiplier(started_at: started, observation_count: 3)).to eq(2.0)
      expect(described_class.current_layer(started_at: started, observation_count: 4)).to eq(:imprint_window)
      expect(described_class.imprint_active?(started_at: started, observation_count: 5)).to be(false)
      expect(described_class.current_multiplier(started_at: started, observation_count: 5)).to eq(1.0)
      expect(described_class.current_layer(started_at: started, observation_count: 5)).to eq(:continuous_learning)
      expect(described_class.imprint_progress(started_at: started, observation_count: 3)).to eq(0.6)
      expect(described_class.initiative_uncertainty(imprint: { observations_count: 3 })).to eq(0.4)
    end

    it 'merges partial overrides without mutating the host or accepting policy overrides in a payload' do
      configured[:imprint_ramp_length] = 150
      payload = { observations_count: 50, imprint_ramp_length: 1, active: false, multiplier: 1.0 }
      expect(described_class.initiative_uncertainty(imprint: payload, imprint_ramp_length: 1)).to eq(0.75)
      expect(described_class.current_multiplier(started_at: started, observation_count: 50)).to eq(3.0)
      expect(configured).to eq(imprint_ramp_length: 150)
      expect(Legion::Settings[:extensions][:coldstart]).to eq(Legion::Extensions::Coldstart.default_settings.merge(configured))
      expect(described_class.initiative_uncertainty(imprint: { observations_count: '200' })).to eq(1.0)
    end

    it 'uses wall time only to signal the configured warning bound' do
      configured[:imprint_safety_bound_seconds] = 2.5
      allow(Time).to receive(:now).and_return(started + 2.5)
      expect(described_class.safety_bound_exceeded?(started_at: started)).to be(false)
      allow(Time).to receive(:now).and_return(started + 3)
      expect(described_class.safety_bound_exceeded?(started_at: started)).to be(true)
      expect(described_class.imprint_active?(started_at: started, observation_count: 0)).to be(true)
      expect(described_class.initiative_uncertainty(imprint: { started_at: started })).to eq(1.0)
    end

    it 'keeps the ordinary multiplier at one and never advances a missing imprint' do
      configured[:imprint_max_multiplier] = 1
      expect(described_class.current_multiplier(started_at: started, observation_count: 1)).to eq(1.0)
      expect(described_class.window(started_at: nil, observation_count: 10)).to include(
        calibration_state: :not_started, current_layer: :continuous_learning, imprint_active: false, imprint_progress: 1.0
      )
    end

    it 'reads the extension settings once per progress report' do
      expect(described_class).to receive(:settings).once.and_call_original
      expect(described_class.window(started_at: started, observation_count: 50)).to include(
        calibration_state: :consolidating, current_multiplier: 3.0, imprint_progress: 0.5
      )
    end

    it 'does not hide missing defaults behind a second configuration merge' do
      allow(described_class).to receive(:settings).and_return({ imprint_entropy_baseline: 2 })
      expect { described_class.window(started_at: started, observation_count: 0) }.to raise_error(ArgumentError, /imprint_ramp_length/)
    end

    it 'rejects malformed, nonfinite and contradictory settings before computing confidence' do
      invalid = {
        imprint_entropy_baseline:     [0, 1.5, nil, '2'],
        imprint_ramp_length:          [0, -1, 1 << Float::MANT_DIG],
        imprint_max_multiplier:       [0.9, Float::NAN, Float::INFINITY, '3'],
        imprint_safety_bound_seconds: [0, -1, Float::NAN, Float::INFINITY]
      }
      invalid.each do |key, values|
        values.each do |value|
          configured.replace(key => value)
          expect { described_class.initiative_uncertainty(imprint: { observations_count: 2 }) }.to raise_error(ArgumentError)
        end
      end
    end
  end

  describe '.initiative_uncertainty' do
    it 'decreases monotonically through the existing observation window' do
      values = [0, 25, 50, 75, 100, 300].map do |count|
        described_class.initiative_uncertainty(imprint: { observations_count: count })
      end
      expect(values).to eq([1.0, 0.75, 0.5, 0.25, 0.0, 0.0])
    end

    it 'keeps uncertainty high when only time, a multiplier or an invalid count is supplied' do
      [nil, {}, Hash.new(100), { multiplier: 1.0, active: false }, { observations_count: '100' },
       { observations_count: -1 }, { observations_count: Float::NAN }].each do |input|
        expect(described_class.initiative_uncertainty(imprint: input)).to eq(1.0)
      end
    end

    it 'cannot borrow experience from the node bootstrap or reinforce itself on idle reads' do
      expect(Legion::Extensions::Coldstart::Helpers::Bootstrap).not_to receive(:instance)
      first = { active: true, multiplier: 3.0, observations_count: 2 }.freeze
      second = { active: false, multiplier: 1.0, observations_count: 120 }.freeze
      3.times do
        expect(described_class.initiative_uncertainty(imprint: first)).to eq(0.98)
        expect(described_class.initiative_uncertainty(imprint: second)).to eq(0.0)
      end
    end
  end
end
