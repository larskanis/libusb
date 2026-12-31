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
require "timeout"

# Test that Transfer#submit_and_wait never leaves a transfer in flight.
#
# No USB device is required, since submission, cancellation and event handling are simulated.
class TestLibusbSubmitAndWait < Minitest::Test
  FakeDevice = Struct.new(:context)
  FakeDevHandle = Struct.new(:device, :pHandle)

  # Simulates a device which never answers, so that the transfer finishes by cancellation only.
  module FakeTransfer
    attr_reader :log, :in_flight
    attr_accessor :cancel_error

    def submit!(&block)
      (@log ||= []) << :submit
      @in_flight = block
    end

    def cancel!
      @log << :cancel
      @cancelled = true
      raise cancel_error if cancel_error
    end

    def handle_events
      sleep 0.01 until @cancelled
      # The first wait after cancellation is interrupted by a signal
      unless @interrupted
        @interrupted = true
        raise LIBUSB::ERROR_INTERRUPTED
      end
      @log << :finished
      cb, @in_flight = @in_flight, nil
      cb.call(self)
    end
  end

  def setup
    context = LIBUSB::Context.new
    @tr = LIBUSB::BulkTransfer.new(dev_handle: FakeDevHandle.new(FakeDevice.new(context), FFI::Pointer::NULL))
    @tr.extend FakeTransfer
    tr = @tr
    context.define_singleton_method(:handle_events) { |*| tr.handle_events }
  end

  def start_thread
    th = Thread.new do
      Thread.current.report_on_exception = false
      @tr.submit_and_wait
    end
    Thread.pass until @tr.in_flight && th.status == "sleep"
    th
  end

  def assert_reaped
    assert_equal [:submit, :cancel, :finished], @tr.log
    assert_nil @tr.in_flight
  end

  def test_thread_kill
    th = start_thread
    th.kill
    assert th.join(5), "thread should terminate"
    assert_reaped
  end

  def test_exception
    th = start_thread
    th.raise IOError, "abc"
    assert_raises(IOError) { th.join(5) }
    assert_reaped
  end

  def test_failing_cancel
    @tr.cancel_error = LIBUSB::ERROR_NOT_FOUND
    th = start_thread
    th.raise IOError, "abc"
    assert_raises(IOError) { th.join(5) }
    assert_reaped
  end

  def test_timeout
    assert_raises(Timeout::Error) do
      Timeout.timeout(0.1) { @tr.submit_and_wait }
    end
    assert_reaped
  end

  def test_failing_submit
    @tr.define_singleton_method(:submit!) { |&_| raise LIBUSB::ERROR_IO }
    assert_raises(LIBUSB::ERROR_IO) { @tr.submit_and_wait }
    assert_nil @tr.log, "a transfer which wasn't submitted should not be cancelled"
  end
end
