# Bose SoundTouch Preset Bridge for Tasmota ESP32
# Save this file as 'bose_bridge.be' and upload it to your Tasmota File System.
# To start it automatically, you can add `load("bose_bridge.be")` to your `autoexec.be` file.

import string

class BoseBridge
  var cl
  var ip
  var presets
  var next_reconnect
  var power_relay
  var powered
  var ws_ready
  var handshake_deadline
  var rx_buffer
  var sync_step
  var next_sync

  def init(ip, power_relay)
    self.ip = ip
    # Zero-based relay powering the speaker; nil disables relay monitoring.
    self.power_relay = power_relay
    self.powered = true
    if power_relay != nil
      self.powered = tasmota.get_power(power_relay) != false
    end
    self.next_reconnect = tasmota.millis(5000)
    self.ws_ready = false
    self.rx_buffer = ""
    self.sync_step = 0
    
    # Preset Configuration
    # Contains both the actual stream URL for UPnP and the Name for the speaker's display.
    self.presets = {
      "1": { "url": "http://st01.dlf.de/dlf/01/128/mp3/stream.mp3", "name": "Deutschlandfunk" },
      "2": { "url": "", "name": "" },
      "3": { "url": "", "name": "" },
      "4": { "url": "http://stream.srg-ssr.ch/m/rsp/mp3_128", "name": "Radio Swiss Pop" },
      "5": { "url": "http://stream.srg-ssr.ch/m/rsc_de/mp3_128", "name": "Radio Swiss Classic" },
      "6": { "url": "http://stream.srg-ssr.ch/m/rsj/mp3_128", "name": "Radio Swiss Jazz" }
    }
    
    self.cl = tcpclient()
    # We do NOT call connect() or sync_presets() here because init() runs 
    # before WiFi is connected. The every_100ms() loop will handle it safely!
  end

  def sync_presets()
    print("BoseBridge: Syncing preset names to speaker display...")
    self.sync_step = 1
    self.next_sync = tasmota.millis()
  end

  def _sync_preset_step(i)
    if i > 6
      print("BoseBridge: Preset sync complete!")
      self.sync_step = 0
      return
    end
    
    var p = self.presets[str(i)]
    if p != nil
      var name_to_send = p["name"]
      if name_to_send == "" || name_to_send == " "
        # A completely empty preset physically disables the button on the speaker!
        # We must give it a dummy name so the button still emits a WebSocket event.
        name_to_send = string.format("Preset %d", i)
      end
      
      var wc = webclient()
      wc.set_timeouts(1000, 250)
      var target = "http://" + self.ip + ":8090/storePreset"
      wc.begin(target)
      wc.add_header("Content-Type", "text/xml; charset=\"utf-8\"")
      
      var xml = string.format("<preset id=\"%d\"><ContentItem source=\"INTERNET_RADIO\" location=\"http://127.0.0.1/silence_%d.mp3\" sourceAccount=\"\"><itemName>%s</itemName></ContentItem></preset>", i, i, name_to_send)
      var code = -1
      try
        code = wc.POST(xml)
      except .. as e
        print("BoseBridge: Preset sync exception - " + str(e))
      end
      wc.close()
      
      print(string.format("BoseBridge: storePreset %d HTTP Code: %d (Name: %s)", i, code, name_to_send))
      if code != 200
        # The WebSocket can be ready before the preset service after boot.
        # Retry this slot instead of permanently leaving its button disabled.
        self.next_sync = tasmota.millis(5000)
        return
      end
    end
    
    # Keep sync work in the driver loop so disconnecting cancels it immediately.
    self.sync_step = i + 1
    self.next_sync = tasmota.millis(500)
  end

  def disconnect()
    if self.cl != nil
      self.cl.close()
    end
    self.ws_ready = false
    self.rx_buffer = ""
    self.sync_step = 0
    self.next_reconnect = tasmota.millis(5000)
  end

  def _update_power(powered)
    if powered == self.powered
      return
    end
    self.powered = powered
    # Cutting mains power may leave TCP reporting connected indefinitely.
    self.disconnect()
    if powered
      print("BoseBridge: Speaker power ON; waiting for speaker to boot.")
    else
      print("BoseBridge: Speaker power OFF; listener stopped.")
    end
  end

  def set_power_handler(cmd, idx)
    if self.power_relay != nil
      self._update_power((idx & (1 << self.power_relay)) != 0)
    end
  end

  def connect()
    self.disconnect()
    self.cl = tcpclient()
    
    print("BoseBridge: Connecting to websocket at " + self.ip + ":8080...")
    try
      self.cl.connect(self.ip, 8080, 250)
      if self.cl.connected()
        print("BoseBridge: Connected! Sending Upgrade headers.")
        var req = "GET / HTTP/1.1\r\n"
        req += "Host: " + self.ip + ":8080\r\n"
        req += "Upgrade: websocket\r\n"
        req += "Connection: Upgrade\r\n"
        req += "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
        req += "Sec-WebSocket-Version: 13\r\n"
        req += "Sec-WebSocket-Protocol: gabbo\r\n\r\n"
        if self.cl.write(req) != size(req)
          self.disconnect()
          return
        end
        self.handshake_deadline = tasmota.millis(5000)
      else
        print("BoseBridge: Connection failed.")
      end
    except .. as e
      print("BoseBridge: Socket exception - " + str(e))
      self.disconnect()
    end
  end

  def play_url(url)
    if url == nil || url == ""
      print("BoseBridge: URL is empty, ignoring.")
      return
    end
    
    var wc = webclient()
    var target = "http://" + self.ip + ":8091/AVTransport/Control"
    
    # 1. Send SetAVTransportURI
    wc.begin(target)
    wc.add_header("Content-Type", "text/xml; charset=\"utf-8\"")
    wc.add_header("SOAPAction", "\"urn:schemas-upnp-org:service:AVTransport:1#SetAVTransportURI\"")
    var set_payload = string.format("<?xml version=\"1.0\" encoding=\"utf-8\"?><s:Envelope s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\" xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body><u:SetAVTransportURI xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID><CurrentURI>%s</CurrentURI><CurrentURIMetaData></CurrentURIMetaData></u:SetAVTransportURI></s:Body></s:Envelope>", url)
    var code1 = wc.POST(set_payload)
    wc.close()
    
    if code1 != 200
      print("BoseBridge: Failed SetAVTransportURI, HTTP Code " + str(code1))
      return
    end
    
    # 2. Send Play command
    wc.begin(target)
    wc.add_header("Content-Type", "text/xml; charset=\"utf-8\"")
    wc.add_header("SOAPAction", "\"urn:schemas-upnp-org:service:AVTransport:1#Play\"")
    var play_payload = "<?xml version=\"1.0\" encoding=\"utf-8\"?><s:Envelope s:encodingStyle=\"http://schemas.xmlsoap.org/soap/encoding/\" xmlns:s=\"http://schemas.xmlsoap.org/soap/envelope/\"><s:Body><u:Play xmlns:u=\"urn:schemas-upnp-org:service:AVTransport:1\"><InstanceID>0</InstanceID><Speed>1</Speed></u:Play></s:Body></s:Envelope>"
    var code2 = wc.POST(play_payload)
    wc.close()
    
    if code2 == 200
      print("BoseBridge: Successfully playing -> " + url)
    else
      print("BoseBridge: Play command failed, HTTP Code " + str(code2))
    end
  end

  # Tasmota automatically calls this function every 100 milliseconds
  def every_100ms()
    if self.power_relay != nil
      self._update_power(tasmota.get_power(self.power_relay) != false)
    end
    if !self.powered || !tasmota.is_network_up()
      return
    end
    if !self.cl.connected()
      # Attempt reconnect every 5 seconds if disconnected
      self.ws_ready = false
      self.rx_buffer = ""
      self.sync_step = 0
      if tasmota.time_reached(self.next_reconnect)
        self.connect()
      end
      return
    end
    
    if self.cl.available() > 0
      self.rx_buffer += self.cl.read()

      if !self.ws_ready
        var header_end = string.find(self.rx_buffer, "\r\n\r\n")
        if header_end >= 0
          if string.find(self.rx_buffer, "HTTP/1.1 101 ") != 0
            print("BoseBridge: WebSocket upgrade rejected; retrying.")
            self.disconnect()
            return
          end
          self.rx_buffer = self.rx_buffer[header_end + 4..]
          self.ws_ready = true
          print("BoseBridge: WebSocket stream established!")
          self.sync_presets()
        elif size(self.rx_buffer) > 4096
          self.disconnect()
          return
        end
      end

      if !self.ws_ready
        if tasmota.time_reached(self.handshake_deadline)
          self.disconnect()
        end
        return
      end
      var data = self.rx_buffer
      
      # Crude string matching over the unmasked websocket frame payload.
      if string.find(data, "SoundTouchSdkInfo") >= 0
        print("BoseBridge: WebSocket stream established and receiving data!")
      end
      
      for i: 1..6
        var match = string.format("<nowSelectionUpdated><preset id=\"%d\">", i)
        var pos = string.find(data, match)
        
        if pos != nil && pos >= 0
          print("BoseBridge: Detected physical press for Preset " + str(i))
          var p = self.presets[str(i)]
          if p != nil
            self.play_url(p["url"])
          end
        end
      end
      # Retain only an incomplete match across TCP reads, without replaying it.
      var keep = size("<nowSelectionUpdated><preset id=\"1\">") - 1
      if size(data) > keep
        self.rx_buffer = data[size(data) - keep..]
      end
    end

    if !self.ws_ready && tasmota.time_reached(self.handshake_deadline)
      print("BoseBridge: WebSocket upgrade timed out; retrying.")
      self.disconnect()
      return
    end
    if self.ws_ready && self.sync_step > 0 && tasmota.time_reached(self.next_sync)
      self._sync_preset_step(self.sync_step)
    end
  end
end

# Instantiate and register the driver with Tasmota
# Relay 0 is POWER1. Use nil if the speaker has a separate power supply.
var bose_bridge_driver = BoseBridge("192.168.178.86", 0)
tasmota.add_driver(bose_bridge_driver)
print("BoseBridge: Tasmota Driver Initialized")
