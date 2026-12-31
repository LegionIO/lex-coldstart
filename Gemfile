# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

data_source = File.expand_path('.ci-dependencies/legion-data', __dir__)
gem 'legion-data', path: data_source if File.directory?(data_source) && File.file?(File.join(data_source, 'legion-data.gemspec'))

# Compile against the preview ABI instead of loading the precompiled SQLite extension.
gem 'sqlite3', force_ruby_platform: RUBY_VERSION.start_with?('4.1.') && RUBY_PATCHLEVEL.negative?

group :development, :test do
  gem 'legionio', '= 1.9.52', require: false
  gem 'lex-agentic-memory', '~> 0.2.27'
  gem 'rspec', '~> 3.13'
  gem 'rubocop', '~> 1.75'
  gem 'rubocop-legion', '~> 0.1'
end
