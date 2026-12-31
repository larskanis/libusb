# This file is part of Libusb for Ruby.
#
# Libusb for Ruby is free software: you can redistribute it and/or modify
# it under the terms of the GNU Lesser General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# Libusb for Ruby is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Lesser General Public License for more details.
#
# You should have received a copy of the GNU Lesser General Public License
# along with Libusb for Ruby.  If not, see <http://www.gnu.org/licenses/>.


require "minitest/autorun"
require "libusb"
require "open3"
require "rbconfig"

# Leaving a callback while libusb holds the event lock resulted in a process abort at libusb_exit.
# See https://github.com/larskanis/libusb/issues/56
class TestLibusbCallbackExit < Minitest::Test
  # The code runs in a subprocess, since a failure aborts or blocks the whole process.
  def run_with_callback(in_callback, in_main)
    skip "only supported on Linux with MRI" unless RUBY_PLATFORM=~/linux/ && RUBY_ENGINE=="ruby"
    skip "libusb version older than 1.0.27" if Gem::Version.new(LIBUSB.version) < Gem::Version.new("1.0.27")

    script = <<-EOT
      require "libusb"
      entered = Queue.new
      ctx = LIBUSB::Context.new
      ctx.set_log_cb(LIBUSB::LOG_CB_CONTEXT) do |_, _, str|
        # This message is emitted while the event lock is held
        if entered.empty? && str.include?("poll() returned")
          entered << true
          #{in_callback}
        end
      end
      ctx.set_option :OPTION_LOG_LEVEL, :LOG_LEVEL_DEBUG
      th = Thread.new do
        Thread.current.report_on_exception = false
        catch(:out) { ctx.handle_events 10 }
      end
      Thread.pass while entered.empty?
      #{in_main}
      ctx.set_option :OPTION_LOG_LEVEL, :LOG_LEVEL_NONE
      ctx.handle_events 0
      ctx.exit
      puts "clean exit"
    EOT
    out, status = Open3.capture2e(RbConfig.ruby, *$LOAD_PATH.flat_map { |pa| ["-I", pa] }, "-e", script)
    assert status.success?, "#{status.inspect}: #{out[0, 1000]}"
    assert_match(/clean exit/, out)
  end

  def test_thread_kill
    run_with_callback("sleep 0.2", "th.kill; th.join")
  end

  def test_process_exit
    run_with_callback("sleep 0.2", "puts 'clean exit'; exit")
  end

  def test_throw
    run_with_callback("throw :out", "begin; th.join; abort 'no error raised'; rescue LocalJumpError; end")
  end

  def test_thread_exit
    run_with_callback("Thread.exit", "begin; th.join; rescue LocalJumpError; end")
  end
end
