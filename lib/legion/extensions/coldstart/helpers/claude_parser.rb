# frozen_string_literal: true

require 'legion/extensions/coldstart/helpers/imprint'

module Legion
  module Extensions
    module Coldstart
      module Helpers
        module ClaudeParser
          module_function

          SECTION_TYPE_MAP = {
            /\bhard rules\b/i                        => :semantic,
            /\bidentity auth\b/i                     => :identity,
            /\barchitecture\b/i                      => :semantic,
            /\bkey concepts?\b|terminology/i         => :semantic,
            /\bproject structure\b/i                 => :semantic,
            /\bdigital worker\b/i                    => :semantic,
            /\bgotcha|caveat|pitfall|known issue/i   => :procedural,
            /\bcli\b|command|usage/i                 => :procedural,
            /\bapi\b|routes?\b|endpoint/i            => :procedural,
            /\bmcp\b/i                               => :procedural,
            /\bconfig|settings?\b|scaffold/i         => :procedural,
            /\bskills?\b/i                           => :procedural,
            /\bdevelopment|conventions?\b|workflow/i => :procedural,
            /\brubocop|lint/i                        => :procedural,
            /\bdependenc/i                           => :semantic,
            /\bfile (map|structure)\b/i              => :semantic,
            /\bwhat is\b/i                           => :semantic,
            /\bpurpose\b/i                           => :semantic,
            /\bstatus|stub|todo\b/i                  => :semantic,
            /\bagentic\b/i                           => :semantic,
            /\bjwt\b|auth|crypt|secur/i              => :procedural,
            /\bsinatra\b|rest\b/i                    => :procedural,
            /\btransport|rabbitmq|amqp/i             => :semantic
          }.freeze

          SECTION_CATEGORIES = {
            /\bgotcha|caveat|pitfall|known issue|error|stub|todo\b/i => :gotchas,
            /\bhard rules?\b/i                                       => :hard_rules,
            /\barchitecture\b|design|key concepts?\b/i               => :architecture,
            /\bdependenc|integration|requirements?\b/i               => :dependencies
          }.freeze

          # Text from a file is an attributed candidate. No heading or
          # filename can supply an operational control or a human observation.
          def parse_document(content:, file_path:, max_traces: nil, **)
            ingest = Legion::Extensions::Coldstart.settings[:ingest]
            raise ArgumentError, 'extensions.coldstart.ingest must be a hash' unless ingest.is_a?(Hash)

            limit = trace_limit(configured: ingest[:max_traces], remaining: max_traces)
            file_type = detect_file_type(file_path)
            sections = split_sections(content)
            source_name = File.basename(file_path)
            dir_context = extract_dir_context(file_path)

            confidence = ingest[:confidence]
            validate_score!(name: :confidence, value: confidence, range: 0..1)
            traces = []
            sections.each do |section|
              trace_type = trace_type_for(heading: section[:heading], default_type: ingest[:default_trace_type])
              section_valence = weights_for(heading: section[:heading], sections: ingest[:sections])
              base_tags = [file_type.to_s, source_name, dir_context].compact
              base_tags << section[:heading_slug] if section[:heading_slug]

              items = extract_items(section[:body])
              items.each do |item|
                return nil if traces.size >= limit

                inline_tags = extract_inline_tags(item)
                traces << {
                  trace_type:          trace_type,
                  content_payload:     item.strip,
                  domain_tags:         (base_tags + inline_tags).uniq,
                  origin:              :imprint,
                  confidence:          confidence,
                  emotional_valence:   section_valence[:valence],
                  emotional_intensity: section_valence[:intensity],
                  heading_slug:        section[:heading_slug],
                  source_file:         file_path
                }
              end
            end

            traces.reject { |t| t[:content_payload].empty? }
          end

          # Detect whether a file is a MEMORY.md or CLAUDE.md
          def detect_file_type(file_path)
            basename = File.basename(file_path).downcase
            if basename.include?('memory') && basename.end_with?('.md')
              :memory
            elsif basename.include?('claude') && basename.end_with?('.md')
              :claude_md
            else
              :markdown
            end
          end

          # Split markdown content into sections by ## headers.
          # Returns Array<Hash{ heading:, heading_slug:, body: }>
          def split_sections(content)
            sections = []
            current = { heading: 'preamble', heading_slug: 'preamble', body: +'' }

            content.each_line do |line|
              if line.match?(/\A##\s+/)
                sections << current unless current[:body].strip.empty?
                heading = line.sub(/\A##\s+/, '').strip
                current = {
                  heading:      heading,
                  heading_slug: slugify(heading),
                  body:         +''
                }
              else
                current[:body] << line
              end
            end
            sections << current unless current[:body].strip.empty?
            sections
          end

          # Extract individual items from a section body.
          # Bullets become individual items; paragraphs become single items;
          # code blocks are kept as single items.
          def extract_items(body) # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
            items = []
            current_item = nil
            in_code_block = false

            body.each_line do |line|
              if line.start_with?('```')
                if in_code_block
                  current_item << line
                  items << current_item
                  current_item = nil
                  in_code_block = false
                else
                  items << current_item if current_item && !current_item.strip.empty?
                  current_item = line
                  in_code_block = true
                end
                next
              end

              if in_code_block
                current_item << line
                next
              end

              if line.match?(/\A\s*[-*]\s+/)
                items << current_item if current_item && !current_item.strip.empty?
                current_item = line.sub(/\A\s*[-*]\s+/, '').strip
              elsif line.match?(/\A\s{2,}[-*]\s+/) || (current_item && line.match?(/\A\s{2,}\S/))
                # Sub-bullet or continuation of current bullet
                current_item ||= +''
                current_item << ' ' << line.strip
              elsif line.strip.empty?
                items << current_item if current_item && !current_item.strip.empty?
                current_item = nil
              elsif current_item
                current_item << ' ' << line.strip
              else
                current_item = line.strip
              end
            end
            items << current_item if current_item && !current_item.strip.empty?

            items.compact.map(&:strip).reject(&:empty?)
          end

          # Extract backtick-quoted terms and bold terms as domain tags.
          def extract_inline_tags(text)
            tags = []
            text.scan(/`([^`]+)`/) { |m| tags << m[0] }
            text.scan(/\*\*([^*]+)\*\*/) { |m| tags << m[0] }
            tags.map { |t| t.gsub(/[^a-zA-Z0-9_\-.]/, '_').downcase }
                .reject { |t| t.length > 60 || t.length < 2 }
                .uniq
          end

          def classify_section(heading)
            trace_type_for(heading: heading, default_type: Legion::Extensions::Coldstart.settings[:ingest][:default_trace_type])
          end

          def classify_valence(heading)
            weights_for(heading: heading, sections: Legion::Extensions::Coldstart.settings[:ingest][:sections])
          end

          def trace_type_for(heading:, default_type:)
            SECTION_TYPE_MAP.each do |pattern, type|
              return type if heading.match?(pattern)
            end

            allowed = Legion::Extensions::Coldstart::Helpers::Imprint::BOOTSTRAP_TRACE_TYPES
            selected = allowed.find { |type| default_type == type || default_type == type.to_s }
            return selected if selected

            raise ArgumentError, "extensions.coldstart.ingest.default_trace_type must be one of #{allowed.join(', ')}"
          end
          private_class_method :trace_type_for

          def weights_for(heading:, sections:)
            raise ArgumentError, 'extensions.coldstart.ingest.sections must be a hash' unless sections.is_a?(Hash)

            match = SECTION_CATEGORIES.find { |pattern, _| heading.match?(pattern) }
            category = match ? match.last : :default
            weights = sections[category]
            raise ArgumentError, "extensions.coldstart.ingest.sections.#{category} must be a hash" unless weights.is_a?(Hash)

            valence = category == :hard_rules ? 0.0 : weights[:valence]
            validate_score!(name: "sections.#{category}.valence", value: valence, range: -1..1)
            validate_score!(name: "sections.#{category}.intensity", value: weights[:intensity], range: 0..1)
            { valence: valence, intensity: weights[:intensity] }
          end
          private_class_method :weights_for

          def trace_limit(configured:, remaining:)
            maximum = Legion::Extensions::Coldstart::MAX_TRACES
            unless configured.is_a?(Integer) && configured.between?(1, maximum)
              raise ArgumentError, "extensions.coldstart.ingest.max_traces must be an integer in 1..#{maximum}"
            end
            return configured if remaining.nil?

            raise ArgumentError, 'max_traces must be a nonnegative integer' unless remaining.is_a?(Integer) && remaining >= 0

            [configured, remaining].min
          end
          private_class_method :trace_limit

          def validate_score!(name:, value:, range:)
            return if (value.is_a?(Integer) || value.is_a?(Float)) && range.cover?(value)

            raise ArgumentError, "extensions.coldstart.ingest.#{name} must be a number in #{range}"
          end
          private_class_method :validate_score!

          # Extract directory context for domain tagging (e.g., "lex-coldstart", "LegionIO").
          def extract_dir_context(file_path)
            parts = file_path.split('/')
            # Find the most meaningful directory name
            meaningful = parts.reverse.find do |p|
              p.match?(/\A(lex-|legion-|Legion|extensions)/) && p != File.basename(file_path)
            end
            meaningful || parts[-2]
          end

          def slugify(text)
            text.downcase.gsub(/[^a-z0-9]+/, '-').gsub(/\A-|-\z/, '')
          end

          def skip_path?(path)
            path.include?('/_deprecated/') ||
              path.include?('/_ignored/') ||
              path.include?('/z_other/') ||
              path.include?('_working/') ||
              path.include?('/test/') ||
              path.include?('/.terraform/') ||
              path.include?('/references/')
          end
        end
      end
    end
  end
end
