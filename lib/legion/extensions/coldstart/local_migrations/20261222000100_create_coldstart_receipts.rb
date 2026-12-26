# frozen_string_literal: true

Sequel.migration do
  change do
    create_table(:coldstart_receipts) do
      String :event_id, size: 64, primary_key: true, null: false
    end
  end
end
