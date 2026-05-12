# Bose SoundTouch Preset Bridge for Tasmota ESP32
# Save this file as 'bose_bridge.be' and upload it to your Tasmota File System.
# To start it automatically, you can add `load("bose_bridge.be")` to your `autoexec.be` file.

import string

class BoseBridge
  var cl
  var ip
  var presets
  var last_reconnect
  var presets_synced

  def init(ip)
    self.ip = ip
    self.last_reconnect = tasmota.millis()
    self.presets_synced = false
    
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
    if self.presets_synced
      return
    end
    print("BoseBridge: Syncing preset names to speaker display...")
    self._sync_preset_step(1)
  end

  def _sync_preset_step(i)
    if i > 6
      print("BoseBridge: Preset sync complete!")
      self.presets_synced = true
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
      var target = "http://" + self.ip + ":8090/storePreset"
      wc.begin(target)
      wc.add_header("Content-Type", "text/xml; charset=\"utf-8\"")
      
      var xml = string.format("<preset id=\"%d\"><ContentItem source=\"INTERNET_RADIO\" location=\"http://127.0.0.1/silence_%d.mp3\" sourceAccount=\"\"><itemName>%s</itemName></ContentItem></preset>", i, i, name_to_send)
      var code = wc.POST(xml)
      wc.close()
      
      print(string.format("BoseBridge: storePreset %d HTTP Code: %d (Name: %s)", i, code, name_to_send))
    end
    
    # Schedule the next preset to sync 500ms from now in the background to avoid freezing the OS
    tasmota.set_timer(500, def() self._sync_preset_step(i + 1) end)
  end

  def connect()
    if self.cl != nil
      self.cl.close()
    end
    self.cl = tcpclient()
    
    print("BoseBridge: Connecting to websocket at " + self.ip + ":8080...")
    try
      self.cl.connect(self.ip, 8080)
      if self.cl.connected()
        print("BoseBridge: Connected! Sending Upgrade headers.")
        var req = "GET / HTTP/1.1\r\n"
        req += "Host: " + self.ip + ":8080\r\n"
        req += "Upgrade: websocket\r\n"
        req += "Connection: Upgrade\r\n"
        req += "Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\n"
        req += "Sec-WebSocket-Version: 13\r\n"
        req += "Sec-WebSocket-Protocol: gabbo\r\n\r\n"
        self.cl.write(req)
        
        # Resync presets automatically in case the speaker rebooted
        self.sync_presets()
      else
        print("BoseBridge: Connection failed.")
      end
    except .. as e
      print("BoseBridge: Socket exception - " + str(e))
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
    if !self.cl.connected()
      # Attempt reconnect every 5 seconds if disconnected
      if tasmota.millis() - self.last_reconnect > 5000
        self.last_reconnect = tasmota.millis()
        self.connect()
      end
      return
    end
    
    if self.cl.available() > 0
      var avail = self.cl.available()
      var data = self.cl.read()
      
      # print(string.format("BoseBridge: Reading %d bytes. Data: %s", avail, data))
      
      # Crude string matching over the unmasked websocket frame payload.
      if string.find(data, "SoundTouchSdkInfo") != nil
        print("BoseBridge: WebSocket stream established and receiving data!")
      end
      
      for i: 1..6
        var match = string.format("<nowSelectionUpdated><preset id=\"%d\">", i)
        var pos = string.find(data, match)
        
        # print(string.format("BoseBridge: Checking preset %d. Match string: %s. Pos result: %s", i, match, str(pos)))
        
        if pos != nil && pos >= 0
          print("BoseBridge: Detected physical press for Preset " + str(i))
          var p = self.presets[str(i)]
          if p != nil
            self.play_url(p["url"])
          end
        end
      end
    end
  end
end

# Instantiate and register the driver with Tasmota
var bose_bridge_driver = BoseBridge("192.168.178.86")
tasmota.add_driver(bose_bridge_driver)
print("BoseBridge: Tasmota Driver Initialized")
