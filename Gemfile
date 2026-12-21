# frozen_string_literal: true

source 'https://rubygems.org'

gemspec

# Pull request checks exercise the matching Legion Data revision.
data_path = File.expand_path('.ci-dependencies/legion-data', __dir__)
gem 'legion-data', path: data_path, require: false if File.directory?(data_path)

group :development, :test do
  gem 'rspec', '~> 3.13'
  gem 'rubocop', '~> 1.75'
  gem 'rubocop-legion', '~> 0.1'
end
