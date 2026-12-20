# frozen_string_literal: true

# Disposable testbed driver: runs one spec file many times on Windows, first
# alone and then four at a time, and counts which examples fail and how often.
# Retire this file with the testbed workflow that calls it, after owner
# acceptance of the Windows measurement.

require 'json'
require 'fileutils'
require 'rbconfig'

SPEC = ENV.fetch('REPEAT_SPEC')
OUT_DIR = ENV.fetch('REPEAT_OUT', 'tmp/windows-repeat')
SERIAL_RUNS = Integer(ENV.fetch('REPEAT_SERIAL', '20'))
LOADED_RUNS = Integer(ENV.fetch('REPEAT_LOADED', '20'))
WORKERS = Integer(ENV.fetch('REPEAT_WORKERS', '4'))
LIMIT = Integer(ENV.fetch('REPEAT_FILE_SECONDS', '300'))

FileUtils.mkdir_p(OUT_DIR)

def kill_tree(pid)
  if RbConfig::CONFIG['host_os'].match?(/mswin|mingw|cygwin/)
    system('taskkill', '/T', '/F', '/PID', pid.to_s, out: File::NULL, err: File::NULL)
  else
    Process.kill('KILL', pid)
  end
rescue StandardError
  nil
end

def run_once(phase, number, worker)
  stem = File.join(OUT_DIR, format('%s-%03d', phase, number))
  env = { 'TEST_ENV_NUMBER' => (worker.zero? ? '' : (worker + 1).to_s), 'PARALLEL_TEST_GROUPS' => WORKERS.to_s }
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  pid = Process.spawn(env, 'ruby', '-S', 'rspec', SPEC, '--format', 'progress',
                      '--format', 'json', '--out', "#{stem}.json",
                      out: "#{stem}.log", err: [:child, :out])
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
  record = { 'phase' => phase, 'run' => number, 'exit' => status&.exitstatus, 'timed_out' => timed_out,
             'seconds' => (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).round(2),
             'seed' => nil, 'examples' => 0, 'failed' => [] }
  if File.file?("#{stem}.json")
    begin
      data = JSON.parse(File.read("#{stem}.json", encoding: 'UTF-8'))
      record['seed'] = data['seed']
      record['examples'] = data.dig('summary', 'example_count').to_i
      record['load_errors'] = data.dig('summary', 'errors_outside_of_examples_count').to_i
      record['failed'] = (data['examples'] || []).select { |example| example['status'] == 'failed' }.map do |example|
        { 'd' => example['full_description'], 'm' => example.dig('exception', 'message').to_s.scrub('?')[0, 400] }
      end
    rescue StandardError => e
      record['json_error'] = "#{e.class}: #{e.message}"[0, 200]
    end
  end
  record
end

def run_phase(phase, runs, workers)
  queue = Queue.new
  runs.times { |number| queue << number }
  records = Array.new(runs)
  lock = Mutex.new
  Array.new(workers) do |worker|
    Thread.new do
      loop do
        number = begin
          queue.pop(true)
        rescue ThreadError
          break
        end
        record = run_once(phase, number, worker)
        records[number] = record
        lock.synchronize do
          puts format('%-7s run %02d  %2d ex  %d fail  %5.1fs  seed %s', phase, number, record['examples'],
                      record['failed'].size, record['seconds'], record['seed'])
          $stdout.flush
        end
      end
    end
  end.each(&:join)
  records
end

phases = { 'serial' => run_phase('serial', SERIAL_RUNS, 1), 'loaded' => run_phase('loaded', LOADED_RUNS, WORKERS) }

lines = ["Repeat of #{SPEC}", '']
phases.each do |phase, records|
  failing = records.count { |record| record['failed'].any? || record['timed_out'] || record['exit'] != 0 }
  lines << "- #{phase}: #{records.size} runs, #{failing} with a failure, #{records.count { |r| r['timed_out'] }} timed out"
  counts = Hash.new(0)
  records.each { |record| record['failed'].each { |failure| counts[failure['d']] += 1 } }
  counts.sort_by { |_, count| -count }.each { |description, count| lines << "  - #{count} x #{description}" }
end
puts lines
File.write(File.join(OUT_DIR, 'summary.json'), JSON.pretty_generate(phases))
summary_file = ENV.fetch('GITHUB_STEP_SUMMARY', nil)
File.write(summary_file, "#{lines.join("\n")}\n", mode: 'a') if summary_file

# This is a measurement, not a gate: the results are read from the artifact.
exit 0
