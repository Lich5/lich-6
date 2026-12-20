# frozen_string_literal: true

# Disposable testbed driver: records the Windows checkout and gem environment,
# then runs a few spec files with full backtraces. Retire this file with the
# testbed workflow that calls it, after owner acceptance of the Windows
# measurement.

require 'json'
require 'fileutils'
require 'rbconfig'

OUT_DIR = ENV.fetch('DIAG_OUT', 'tmp/windows-diag')
SPECS = ENV.fetch('DIAG_SPECS').split(',').map(&:strip)
FileUtils.mkdir_p(OUT_DIR)

def section(title)
  puts '', "== #{title}"
  $stdout.flush
end

section 'ruby'
puts RUBY_DESCRIPTION, "Gem::VERSION #{Gem::VERSION}", "Gem.platforms #{Gem.platforms.map(&:to_s).inspect}"
puts "GEM_PATH=#{ENV.fetch('GEM_PATH', nil)}", "GEM_HOME=#{ENV.fetch('GEM_HOME', nil)}"
puts "Gem.dir #{Gem.dir}", "Gem.path #{Gem.path.inspect}"

section 'git line-ending settings'
system('git', 'config', '--show-origin', '--get-all', 'core.autocrlf')
system('git', 'config', '--show-origin', '--get-all', 'core.eol')

section 'line endings in the checkout'
%w[Gemfile Gemfile.lock .rspec lib/version.rb].each do |path|
  next puts("#{path}: missing") unless File.file?(path)

  bytes = File.binread(path)
  puts format('%s bytes=%d crlf=%d first=%p', path, bytes.bytesize, bytes.scan("\r\n").size, bytes[0, 6])
rescue StandardError => e
  puts "#{path}: #{e.class}: #{e.message}"
end

section 'installed rspec, psych and diff-lcs gems'
Gem::Specification.select { |spec| spec.name.match?(/\A(rspec|rspec-.*|psych|diff-lcs)\z/) }
                  .sort_by { |spec| [spec.name, spec.version] }.each do |spec|
  puts format('%s %s platform=%s default=%s dir=%s', spec.name, spec.version, spec.platform,
              spec.default_gem?, spec.base_dir)
end

section 'psych as RubyGems sees it'
begin
  dependency = Gem::Dependency.new('psych', '>= 0.a')
  puts "matching_specs #{dependency.matching_specs.map(&:full_name).inspect}"
  puts "matching_specs(true) #{dependency.matching_specs(true).map(&:full_name).inspect}"
  puts "loaded #{Gem.loaded_specs['psych']&.full_name.inspect}"
  puts "stubs #{Gem::Specification.stubs_for('psych').map { |stub| [stub.full_name, stub.platform.to_s] }.inspect}"
rescue StandardError => e
  puts "#{e.class}: #{e.message}"
end

section 'RSpec::Support::Differ in a clean process'
begin
  require 'rspec/support'
  puts "rspec-support #{RSpec::Support::Version::STRING}"
  require 'rspec/support/differ'
  puts "Differ #{defined?(RSpec::Support::Differ).inspect} from #{$LOADED_FEATURES.grep(/support.differ/).inspect}"
rescue StandardError, LoadError => e
  puts "#{e.class}: #{e.message}"
end

SPECS.each do |path|
  name = File.basename(path, '.rb')
  json_path = File.join(OUT_DIR, "#{name}.json")
  log_path = File.join(OUT_DIR, "#{name}.log")
  section "rspec #{path}"
  system('ruby', '-S', 'rspec', path, '--backtrace', '--format', 'progress',
         '--format', 'json', '--out', json_path, out: log_path, err: [:child, :out])
  puts "exit #{$?.exitstatus}"
  next puts('no JSON written') unless File.file?(json_path)

  data = JSON.parse(File.read(json_path, encoding: 'UTF-8'))
  puts data['summary_line']
  shown = {}
  (data['examples'] || []).select { |example| example['status'] == 'failed' }.each do |example|
    exception = example['exception'] || {}
    key = [exception['class'], exception['message'].to_s[0, 60]]
    shown[key] = shown.fetch(key, 0) + 1
    next if shown[key] > 2

    puts '', "FAILED #{example['full_description']} (#{example['file_path']}:#{example['line_number']})"
    puts "#{exception['class']}: #{exception['message'].to_s.scrub('?')[0, 1200]}"
    (exception['backtrace'] || []).first(45).each { |frame| puts "    #{frame}" }
  end
  puts '', 'distinct failures:'
  shown.each { |(klass, message), count| puts "  #{count} x #{klass}: #{message}" }
  $stdout.flush
end

# This is a measurement, not a gate: the results are read from the log and artifact.
exit 0
