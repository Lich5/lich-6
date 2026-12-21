# frozen_string_literal: true

# Disposable testbed probe for issue 2727. It starts the real launcher from a saved
# geometry file in real Chrome and reads the window back from Windows itself.
require_relative '../../spec_helper'
require_relative '../../login_spec_helper'
require 'common/webui_launcher'
require_relative '../../support/webui_launcher_fakes'
require 'json'
require 'open3'
require 'tmpdir'

RSpec.describe 'WebUI launcher placement probe' do
  scales = ENV.fetch('PLACEMENT_SCALES', '1,1.25').split(',')
  # The control drops the switch and only records what an unreachable window does.
  control = ENV['PLACEMENT_CONTROL'] == 'true'
  # name => [position, whether the title bar is out of reach as saved]
  cases = { 'normal' => [[60, 40], false], 'far' => [[5000, 4000], true], 'left' => [[-3000, 100], true],
            'above' => [[60, -900], true], 'title above' => [[60, -60], true], 'below' => [[60, 3000], true],
            'issue 2710' => [[3746, 1112], true] }

  def edge_path
    roots = ENV.values_at('PROGRAMFILES(X86)', 'PROGRAMFILES').compact
    roots.map { |root| File.join(root, 'Microsoft/Edge/Application/msedge.exe') }.find { |path| File.file?(path) } || raise('Edge not found')
  end

  def os_window(pid)
    return unless OS.windows?

    out, status = Open3.capture2('powershell.exe', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
                                 File.join(__dir__, 'window_rect.ps1'), pid.to_s)
    status.success? ? JSON.parse(out).first : nil
  end

  scales.product(cases.to_a).each do |scale, (name, (position, unreachable))|
    it "opens #{name} #{position.inspect} at scale #{scale}" do
      fixtures = WebUISpecSupport::Launcher
      Dir.mktmpdir('placement-') do |dir|
        store = Lich::Common::WebUILauncher::WindowGeometryStore.new(data_dir: dir)
        expect(store.save(width: 700, height: 560, position: position)).to be_truthy
        service = Lich::WebUI::Service.new
        pid = nil
        launcher = nil
        # The launcher opens its own window. The probe adds the display scale, and
        # the control removes the switch under test.
        browser = ENV['PLACEMENT_BROWSER'] == 'edge' ? edge_path : Lich::WebUI::BrowserLauncher.app_browser_path
        used = nil
        allow(Process).to receive(:spawn).and_wrap_original do |original, *command, **options|
          app = command.index { |part| part.to_s.start_with?('--app=') }
          next original.call(*command, **options) unless app

          command.insert(app, "--force-device-scale-factor=#{scale}")
          command.delete(Lich::WebUI::BrowserLauncher::RUN_WHILE_UNSEEN) if control
          used = command.grep(/\A--disable-backgrounding/)
          pid = original.call(*command, **options)
        end
        launcher = Lich::Common::WebUILauncher.new(
          data_dir: dir, catalog: fixtures::ReduxCatalogFixture.new(entries: []), service: service,
          executor: fixtures::ImmediateExecutor.new, geometry_store: store, on_launch: proc {},
          browser_path: browser, frontend_locator: fixtures::ReduxFrontendLocator
        )
        begin
          launcher.start
          started = Time.now
          deadline = started + 20
          sleep 0.1 until launcher.instance_variable_get(:@geometry_dirty) || Time.now > deadline
          reported = launcher.instance_variable_get(:@geometry_dirty)
          seconds = (Time.now - started).round(1)
          connected = launcher.instance_variable_get(:@viewer_attached)
          sleep 3
          window = os_window(pid)
          launcher.close
          saved = store.load[:position]
          row = { case: name, scale: scale, asked: position, saved: saved, connected: connected, reported: reported, seconds: seconds, browser: File.basename(browser), switches: used, window: window }
          File.open(ENV.fetch('PLACEMENT_LOG', 'placement.jsonl'), 'a') { |file| file.puts(JSON.generate(row)) }
          puts JSON.generate(row)
          if OS.windows?
            expect(window).not_to be_nil
            left, top, right, = window['rect']
            work = window['work']
            across = [right, work[2]].min - [left, work[0]].max
            reachable = across >= 100 && top >= work[1] - 16 && top + 16 <= work[3]
            expect(reachable).to be(true) unless control && unreachable
          end
          expect(saved).to eq(position) unless unreachable
        ensure
          launcher&.close
          service.stop
          begin
            Process.kill('KILL', pid) if pid
          rescue SystemCallError
            nil
          end
        end
      end
    end
  end
end
