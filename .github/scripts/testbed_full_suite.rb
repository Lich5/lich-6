# frozen_string_literal: true

# Disposable testbed driver: runs every spec file in its own RSpec process on
# Windows and records per-example results. Retire this file with the testbed
# workflow that calls it, after owner acceptance of the Windows measurement.
#
# Each file gets a time limit so one hanging file cannot stall the job. Four
# workers mirror the Linux job (parallel_rspec -n 4), including the
# TEST_ENV_NUMBER values parallel_tests gives its workers.

require 'json'
require 'fileutils'
require 'rbconfig'

OUT_DIR = ENV.fetch('FULL_SUITE_OUT', 'tmp/windows-full')
LIMIT = Integer(ENV.fetch('FULL_SUITE_FILE_SECONDS', '300'))
WORKERS = Integer(ENV.fetch('FULL_SUITE_WORKERS', '4'))

FileUtils.mkdir_p(File.join(OUT_DIR, 'json'))
FileUtils.mkdir_p(File.join(OUT_DIR, 'log'))

files = Dir.glob('spec/**/*_spec.rb').reject { |path| path.include?('node_modules') }.sort
queue = Queue.new
files.each_with_index { |path, index| queue << [path, index] }
results = Array.new(files.size)
print_lock = Mutex.new

def kill_tree(pid)
  if RbConfig::CONFIG['host_os'].match?(/mswin|mingw|cygwin/)
    system('taskkill', '/T', '/F', '/PID', pid.to_s, out: File::NULL, err: File::NULL)
  else
    Process.kill('KILL', pid)
  end
rescue StandardError
  nil
end

def run_file(path, index, worker)
  slug = format('%04d', index)
  json_path = File.join(OUT_DIR, 'json', "#{slug}.json")
  log_path = File.join(OUT_DIR, 'log', "#{slug}.log")
  env = {
    'TEST_ENV_NUMBER'      => (worker.zero? ? '' : (worker + 1).to_s),
    'PARALLEL_TEST_GROUPS' => WORKERS.to_s
  }
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  pid = Process.spawn(env, 'ruby', '-S', 'rspec', path, '--format', 'progress',
                      '--format', 'json', '--out', json_path,
                      out: log_path, err: [:child, :out])
  status = nil
  timed_out = false
  loop do
    _, status = Process.wait2(pid, Process::WNOHANG)
    break if status

    if Process.clock_gettime(Process::CLOCK_MONOTONIC) - started > LIMIT
      timed_out = true
      kill_tree(pid)
      _, status = Process.wait2(pid)
      break
    end
    sleep 0.2
  end
  seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(2)
  record = { 'file' => path, 'slug' => slug, 'exit' => status&.exitstatus, 'seconds' => seconds,
             'timed_out' => timed_out, 'examples' => 0, 'failures' => 0, 'pending' => 0,
             'load_errors' => 0, 'json' => false, 'seed' => nil, 'rows' => [] }
  if File.file?(json_path)
    begin
      data = JSON.parse(File.read(json_path, encoding: 'UTF-8'))
      summary = data['summary'] || {}
      record['json'] = true
      record['seed'] = data['seed']
      record['examples'] = summary['example_count'].to_i
      record['failures'] = summary['failure_count'].to_i
      record['pending'] = summary['pending_count'].to_i
      record['load_errors'] = summary['errors_outside_of_examples_count'].to_i
      record['rows'] = (data['examples'] || []).map do |example|
        row = { 'f' => path, 'd' => example['full_description'], 's' => example['status'],
                'l' => example['line_number'] }
        exception = example['exception']
        if exception
          row['c'] = exception['class']
          row['m'] = exception['message'].to_s.scrub('?')[0, 400]
        end
        row
      end
    rescue StandardError => e
      record['json_error'] = "#{e.class}: #{e.message}"[0, 200]
    end
  end
  record
end

threads = Array.new(WORKERS) do |worker|
  Thread.new do
    loop do
      path, index = begin
        queue.pop(true)
      rescue ThreadError
        break
      end
      record = run_file(path, index, worker)
      results[index] = record
      print_lock.synchronize do
        flag = if record['timed_out'] then 'TIMEOUT'
               elsif !record['json'] then 'NOJSON'
               elsif record['load_errors'].positive? then 'LOADERR'
               elsif record['failures'].positive? then 'FAIL'
               else 'ok'
               end
        puts format('%-7s %4d ex %3d fail %6.1fs  %s', flag, record['examples'],
                    record['failures'], record['seconds'], path)
        $stdout.flush
      end
    end
  end
end
threads.each(&:join)

rows = results.flat_map { |record| record.delete('rows') }
File.open(File.join(OUT_DIR, 'examples.jsonl'), 'w') do |io|
  rows.each { |row| io.puts(JSON.generate(row)) }
end

totals = {
  'spec_files'       => results.size,
  'examples'         => results.sum { |r| r['examples'] },
  'failures'         => results.sum { |r| r['failures'] },
  'pending'          => results.sum { |r| r['pending'] },
  'timed_out_files'  => results.count { |r| r['timed_out'] },
  'no_json_files'    => results.count { |r| !r['json'] },
  'load_error_files' => results.count { |r| r['load_errors'].positive? },
  'failing_files'    => results.count { |r| r['failures'].positive? },
  'file_limit'       => LIMIT,
  'workers'          => WORKERS,
  'ruby'             => RUBY_DESCRIPTION,
  'sha'              => ENV.fetch('GITHUB_SHA', nil)
}
File.write(File.join(OUT_DIR, 'summary.json'), JSON.pretty_generate('totals' => totals, 'files' => results))

lines = ['Full Ruby suite on Windows, one process per spec file', '']
totals.each { |key, value| lines << "- #{key}: #{value}" }
puts lines
summary_file = ENV.fetch('GITHUB_STEP_SUMMARY', nil)
File.write(summary_file, "#{lines.join("\n")}\n", mode: 'a') if summary_file

# This is a measurement, not a gate: the results are read from the artifact.
exit 0
