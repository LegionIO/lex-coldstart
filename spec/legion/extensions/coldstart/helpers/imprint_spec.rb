# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'

RSpec.describe Legion::Extensions::Coldstart::Helpers::Imprint do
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

  describe '.initiative_uncertainty' do
    it 'decreases monotonically through the existing observation window' do
      values = [0, 25, 50, 75, 100, 300].map do |count|
        described_class.initiative_uncertainty(imprint: { observations_count: count })
      end
      expect(values).to eq([1.0, 0.75, 0.5, 0.25, 0.0, 0.0])
    end

    it 'keeps uncertainty high when only time, a multiplier or an invalid count is supplied' do
      [nil, {}, { multiplier: 1.0, active: false }, { observations_count: '100' },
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
