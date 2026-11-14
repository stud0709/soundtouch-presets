# Load this file, then run run_bridge_tests("bose_bridge.be") separately.
import string

# Declare globals before methods reference them; compile() replaces this class.
var bridge_test_clock = nil
var bridge_test_http = nil
class TestBoseBridge end

class BridgeTestClock
  var now, power, online, posts, code, fail_post, connects, sockets
  def init()
    self.now = 0
    self.power = true
    self.online = true
    self.posts = 0
    self.code = 200
    self.fail_post = false
    self.connects = 0
    self.sockets = []
  end
  def millis(delay)
    if delay == nil delay = 0 end
    return self.now + delay
  end
  def time_reached(deadline) return self.now >= deadline end
  def get_power(relay) return self.power end
  def is_network_up() return self.online end
end

class BridgeTestSocket
  var up, incoming, closed, accept, short_write
  def init()
    self.up = false
    self.incoming = ""
    self.closed = false
    self.accept = true
    self.short_write = false
  end
  def connect(ip, port, timeout)
    bridge_test_clock.connects += 1
    self.up = self.accept
    return self.up
  end
  def connected() return self.up end
  def close() self.up = false self.closed = true end
  def write(data)
    if self.short_write return 0 end
    return size(data)
  end
  def available() return size(self.incoming) end
  def read()
    var data = self.incoming
    self.incoming = ""
    return data
  end
end

class BridgeTestHTTP
  var closed
  def init() self.closed = false end
  def set_timeouts(a, b) end
  def begin(url) end
  def add_header(name, value) end
  def POST(xml)
    bridge_test_clock.posts += 1
    if bridge_test_clock.fail_post raise "test_error", "HTTP unavailable" end
    return bridge_test_clock.code
  end
  def close() self.closed = true end
end

def bridge_test_socket()
  var socket = BridgeTestSocket()
  bridge_test_clock.sockets.push(socket)
  return socket
end
def bridge_test_webclient()
  bridge_test_http = BridgeTestHTTP()
  return bridge_test_http
end

def run_bridge_tests(source_path)
  var f = open(source_path, "r")
  var source = f.read()
  f.close()
  source = source[0..string.find(source, "# Instantiate and register") - 1]
  source = string.replace(source, "BoseBridge", "TestBoseBridge")
  source = string.replace(source, "tasmota.", "bridge_test_clock.")
  source = string.replace(source, "tcpclient()", "bridge_test_socket()")
  source = string.replace(source, "webclient()", "bridge_test_webclient()")
  compile(source)()

  bridge_test_clock = BridgeTestClock()
  var b = TestBoseBridge("speaker", 0)
  # Initial delay and Wi-Fi guard.
  b.every_100ms()
  assert(bridge_test_clock.connects == 0)
  bridge_test_clock.now = 5000
  bridge_test_clock.online = false
  b.every_100ms()
  assert(bridge_test_clock.connects == 0)
  bridge_test_clock.online = true
  b.every_100ms()
  assert(bridge_test_clock.connects == 1)
  assert(!b.ws_ready && bridge_test_clock.posts == 0)

  # A TCP connection is not yet a successful WebSocket upgrade.
  b.cl.incoming = "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\n"
  b.every_100ms()
  assert(!b.ws_ready && bridge_test_clock.posts == 0)
  b.cl.incoming = "\r\n"
  b.every_100ms()
  assert(b.ws_ready && b.sync_step == 2 && bridge_test_clock.posts == 1)

  # Failed HTTP writes retry the same slot, including thrown exceptions.
  bridge_test_clock.now += 500
  bridge_test_clock.code = 503
  b.every_100ms()
  assert(b.sync_step == 2 && bridge_test_clock.posts == 2)
  bridge_test_clock.now += 4999
  b.every_100ms()
  assert(bridge_test_clock.posts == 2)
  bridge_test_clock.now += 1
  bridge_test_clock.fail_post = true
  b.every_100ms()
  assert(b.sync_step == 2 && bridge_test_http.closed)
  bridge_test_clock.fail_post = false
  bridge_test_clock.code = 200
  bridge_test_clock.now += 5000
  b.every_100ms()
  assert(b.sync_step == 3)

  # The midnight relay event closes even a socket still reporting connected.
  var old_socket = b.cl
  b.set_power_handler(0, 0)
  bridge_test_clock.power = false
  assert(old_socket.closed && !b.ws_ready && b.sync_step == 0)
  var attempts = bridge_test_clock.connects
  var posts = bridge_test_clock.posts
  bridge_test_clock.now += 21600000
  b.every_100ms()
  assert(bridge_test_clock.connects == attempts && bridge_test_clock.posts == posts)

  # At 06:00, allow boot and establish a NEW socket before resyncing.
  bridge_test_clock.power = true
  b.set_power_handler(0, 1)
  b.every_100ms()
  assert(bridge_test_clock.connects == attempts)
  bridge_test_clock.now += 5000
  b.every_100ms()
  assert(b.cl != old_socket && bridge_test_clock.connects == attempts + 1)
  b.cl.incoming = "HTTP/1.1 101 Switching Protocols\r\n\r\n"
  b.every_100ms()
  for i: 1..6
    bridge_test_clock.now += 500
    b.every_100ms()
  end
  assert(b.ws_ready && b.sync_step == 0 && bridge_test_clock.posts == posts + 6)

  # A button event split over TCP reads plays once through the fake HTTP client.
  posts = bridge_test_clock.posts
  b.cl.incoming = "<nowSelectionUpdated><preset "
  b.every_100ms()
  assert(bridge_test_clock.posts == posts)
  b.cl.incoming = "id=\"1\">"
  b.every_100ms()
  assert(bridge_test_clock.posts == posts + 2)
  b.cl.incoming = "unrelated data"
  b.every_100ms()
  assert(bridge_test_clock.posts == posts + 2)

  # Polling catches a relay change even without the power callback.
  bridge_test_clock.power = false
  b.every_100ms()
  assert(!b.powered && !b.cl.connected())
  bridge_test_clock.power = true
  b.every_100ms()
  assert(b.powered)
  bridge_test_clock.now += 5000
  b.every_100ms()
  b.cl.incoming = "HTTP/1.1 503 Unavailable\r\n\r\n"
  b.every_100ms()
  assert(!b.cl.connected() && b.sync_step == 0)

  # A silent peer cannot keep a half-open WebSocket handshake indefinitely.
  bridge_test_clock.now += 5000
  b.every_100ms()
  bridge_test_clock.now += 5000
  b.every_100ms()
  assert(!b.cl.connected() && !b.ws_ready)

  # A speaker with a separate power supply ignores the local relay.
  var independent = TestBoseBridge("speaker", nil)
  independent.set_power_handler(0, 0)
  assert(independent.powered)

  print("BoseBridge regression tests: PASS")
  return true
end
