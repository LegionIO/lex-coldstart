# frozen_string_literal: true

require 'legion/data/local'
require 'legion/data/helper'
require 'legion/logging/helper'
require 'legion/settings/helper'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        # Memory owns each individual write. A batch can finish only partially.
        class LocalImport
          include Legion::Data::Helper
          include Legion::Logging::Helper
          include Legion::Settings::Helper

          class Rejected < StandardError
            attr_reader :reason

            def initialize(reason:, **)
              @reason = reason
              super(reason.to_s)
            end
          end

          def commit(traces:, agent_id: nil, **)
            @opened_local = false
            @stored = []
            @pairs = []
            @prepared = []
            @unknown = false
            @pending_trace_id = @pending_link = nil
            prepare_scope(agent_id: agent_id)
            validate_candidates(traces: traces)
            prepare_connection
            write_batch(traces: traces)
          rescue Rejected => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: e.reason)
          rescue LoadError => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: :memory_unavailable)
          rescue Sequel::Error, IOError, SystemCallError => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: :local_store_unavailable)
          ensure
            close_owned_connection
          end

          def prepare_scope(agent_id:, **)
            @configured_scope = agent_id.nil?
            gem 'lex-agentic-memory', '>= 0.2.27'
            require 'legion/extensions/agentic/memory/settings'
            require 'legion/extensions/agentic/memory/trace/helpers/trace_scope'
            selected = agent_id.nil? ? Legion::Extensions::Agentic::Memory.settings[:agent_id] : agent_id
            @scope = Legion::Extensions::Agentic::Memory::Trace::Helpers::TraceScope.new(agent_id: selected)
            raise Rejected.new(reason: :invalid_scope) unless @scope.valid?
            raise Rejected.new(reason: :disabled) unless settings[:enabled].equal?(true)

            @agent_id = @scope.agent_id
            @link_limit = settings[:ingest][:coactivation_limit]
            return if @link_limit.is_a?(Integer) && @link_limit.between?(0, Legion::Extensions::Coldstart::MAX_LINKED_TRACES_PER_SECTION)

            raise ArgumentError, 'extensions.coldstart.ingest.coactivation_limit must be an integer in 0..10'
          end

          def validate_candidates(traces:, **)
            return if traces.all? { |candidate| @scope.permits?(tags: candidate[:domain_tags]) }

            raise Rejected.new(reason: :identity_required)
          end

          def prepare_connection(**)
            existing = local_data_connected?

            # Native registration migrates immediately on an open handle.
            # Do not prepare an uninitialized caller-owned connection here.
            registrations = Legion::Data::Local.registered_migrations
            if existing && (!local_data_connected? || !registrations.key?(:memory) || !registrations.key?(:coldstart))
              raise Rejected.new(reason: :local_store_unavailable)
            end

            require 'legion/extensions/coldstart/helpers/bootstrap'
            require 'legion/extensions/agentic/memory/trace/client'
            unless existing
              Legion::Data::Local.setup
              @opened_local = true
            end
            raise Rejected.new(reason: :local_store_unavailable) unless local_data_connected?

            require 'legion/extensions/agentic/memory/trace/models/trace'
            require 'legion/extensions/agentic/memory/trace/models/association'
            Legion::Data::Model::Local::Memory::Trace.on.select(:trace_id, :partition_id).columns!
            Legion::Data::Model::Local::Memory::Association.on.select(:trace_id_a, :partition_id).columns!
          end

          def close_owned_connection(**)
            return unless @opened_local && local_data_connected?

            Legion::Data::Local.shutdown
          end

          def write_batch(traces:, **)
            imprint = Legion::Extensions::Coldstart::Helpers::Bootstrap.instance.imprint_active?
            @prepared = traces.map do |candidate|
              Legion::Extensions::Agentic::Memory::Trace::Helpers::Trace.new_trace(
                type: candidate[:trace_type], content_payload: candidate[:content_payload], domain_tags: candidate[:domain_tags],
                origin: :imprint, confidence: candidate[:confidence], imprint_active: imprint, partition_id: @agent_id,
                emotional_valence: candidate[:emotional_valence], emotional_intensity: candidate[:emotional_intensity]
              )
            end
            store = Legion::Extensions::Agentic::Memory::Trace::Helpers::Store.new(
              partition_id: @agent_id, identity: nil, selection: { trace_ids: [] }
            )
            write_candidates(store: store)
            link_candidates(store: store, traces: traces)
            verify_batch(traces: traces)
            current_context!

            log.info "action=local_import committed=true traces=#{@stored.size} links=#{@pairs.size}"
            { success: true, complete: true, committed: true, agent_id: @agent_id,
              traces_stored: @stored.size, links_recorded: @pairs.size, traces: @stored }
          rescue Rejected, Sequel::Error, IOError, SystemCallError,
                 Legion::Extensions::Agentic::Memory::Trace::Helpers::LocalPersistence::WriteConflict => e
            handle_exception(e, level: :warn, operation: :coldstart_local_import)
            failure(reason: e.is_a?(Rejected) ? e.reason : :persistence_failed)
          end

          def write_candidates(store:, **)
            @prepared.each do |trace|
              current_context!
              @pending_trace_id = trace[:trace_id]
              raise Rejected.new(reason: :persistence_failed) unless store.write_trace(trace: trace) == @pending_trace_id

              @unknown = true
              raise Rejected.new(reason: :persistence_failed) unless store.flush.equal?(true) && !store.pending_changes?

              @unknown = false
              @stored << { trace_id: @pending_trace_id, trace_type: trace[:trace_type], strength: trace[:strength], success: true }
              @pending_trace_id = nil
              current_context!
            end
          end

          def link_candidates(store:, traces:, **)
            groups = traces.each_with_index.group_by { |candidate, _index| candidate.values_at(:source_file, :heading_slug) }
            groups.each_value do |entries|
              entries.first(@link_limit).map { |_candidate, index| @stored.fetch(index)[:trace_id] }.combination(2) do |left, right|
                current_context!
                @pending_link = [left, right]
                raise Rejected.new(reason: :persistence_failed) unless store.record_coactivation!(trace_id_a: left, trace_id_b: right)

                @unknown = true
                raise Rejected.new(reason: :persistence_failed) unless store.flush.equal?(true) && !store.pending_changes?

                @unknown = false
                @pairs << @pending_link
                @pending_link = nil
                current_context!
              end
            end
          end

          def verify_batch(traces:, **)
            client = Legion::Extensions::Agentic::Memory::Trace::Client.new
            ids = @stored.map { |result| result[:trace_id] }
            raise Rejected.new(reason: :persistence_failed) unless ids.uniq.size == traces.size

            traces.each_with_index do |candidate, index|
              result = client.trace(trace_id: ids.fetch(index), agent_id: @agent_id, identity: nil)
              row = result[:trace]
              unless result[:success] && result[:found] && row[:content_payload] == candidate[:content_payload] &&
                     row[:origin] == :imprint && row[:partition_id] == @agent_id
                raise Rejected.new(reason: :persistence_failed)
              end
            end
            @pairs.each do |left, right|
              forward = Legion::Data::Model::Local::Memory::Association.on.first(
                partition_id: @agent_id, trace_id_a: left, trace_id_b: right
              )
              reverse = Legion::Data::Model::Local::Memory::Association.on.first(
                partition_id: @agent_id, trace_id_a: right, trace_id_b: left
              )
              next if forward&.fetch(:coactivation_count) == 1 && reverse&.fetch(:coactivation_count) == 1

              raise Rejected.new(reason: :persistence_failed)
            end
          end

          def current_context!(**)
            raise Rejected.new(reason: :local_store_unavailable) unless local_data_connected?
            return unless @configured_scope

            current = Legion::Extensions::Agentic::Memory::Trace::Helpers::TraceScope.new(
              agent_id: Legion::Extensions::Agentic::Memory.settings[:agent_id]
            )
            raise Rejected.new(reason: :scope_changed) unless current.valid? && current.agent_id == @agent_id
          end

          def failure(reason:, **)
            log.warn "action=local_import status=failed reason=#{reason}"
            { success: false, complete: false, committed: @unknown ? nil : false, error: reason,
              traces_stored: @unknown ? nil : @stored.size, links_recorded: @unknown ? nil : @pairs.size,
              confirmed_traces_stored: @stored.size, confirmed_links_recorded: @pairs.size, traces: @stored,
              prepared_trace_ids: @prepared.map { |trace| trace[:trace_id] },
              pending_trace_id: @pending_trace_id, pending_link: @pending_link }
          end
        end
      end
    end
  end
end
