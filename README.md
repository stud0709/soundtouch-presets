# Bose SoundTouch Tasmota Bridge

**TL;DR:** This Berry script runs entirely on an ESP32 powered by Tasmota. It connects to a legacy Bose SoundTouch speaker over your local network to intercept physical preset button presses and automatically redirect them to play your custom internet radio streams via local UPnP. This fully revives the physical buttons on the device after the Bose Cloud retirement, without requiring any other external servers!

## Setup Instructions

1. **Get and Configure a Tasmota device** -  I've got [this smart plug](https://www.amazon.de/Eightree-Tasmota-Steckdose-Energiemessung-Echtzeit/dp/B0CHML3GZ3). Connect it to the same network as your SoundTouch speaker.
2. **Set a static IP for SoundTouch** - Set a DHCP reservation for your SoundTouch speaker in your router.
3. **Configure the Script:** Open `bose_bridge.be` in a text editor.
   * Scroll to the very bottom and replace `"192.168.178.86"` with the local IP address of your SoundTouch speaker.
   * Edit the `self.presets` dictionary to include your desired streaming URLs (must be direct audio streams, e.g., MP3/Icecast) and the names you want to appear on the speaker's display. Leave unused presets as empty strings `""`.
4. **Upload to Tasmota:** Open the Tasmota Web UI, go to **Consoles** -> **Manage File System**, and upload your modified `bose_bridge.be` file.

![Manage File System](./images/manage_file_system.png)

5. **Enable Auto-Start:** In the Tasmota File System, create a new file named `autoexec.be` (or edit the existing one) and add the following line:
   ```berry
   load("bose_bridge.be")
   ```
6. **Reboot:** Restart your Tasmota device. The script will automatically boot in the background, sync your presets, and wait for button presses!

## How it Works (A Bird's Eye View)

The Bose SoundTouch speakers originally relied entirely on the Bose Cloud to map physical buttons (1-6) to TuneIn radio stations. With the cloud service dead, pressing a physical button does absolutely nothing.

However, the speaker still exposes a local, undocumented WebSocket API (port `8080`, `gabbo` protocol) that broadcasts an XML event (`<nowSelectionUpdated>`) whenever a physical button is pressed—*but only if the speaker thinks the button has a configured preset!* 

Here is how the Tasmota script bridges the gap:

### 1. The Dummy Injection
If a preset slot is empty, the speaker physically turns off the button, and it won't emit any WebSocket events. When the Tasmota script boots, it uses the `/storePreset` HTTP API to inject "dummy" configurations into the speaker's internal memory. This tricks the hardware into keeping the buttons "alive."

### 2. The Listener
Once the presets are synced, Tasmota maintains a persistent, low-level TCP socket connection to the speaker's WebSocket stream. It runs quietly in the background, checking the socket every 100 milliseconds for incoming data without blocking the Tasmota operating system.

### 3. The Trigger
When you walk up to the speaker and press a physical button (e.g., Preset 1), the speaker broadcasts a `<nowSelectionUpdated><preset id="1">` event over the WebSocket.

### 4. The Execution
The Berry script intercepts this exact XML string. It looks up your custom stream URL from the configuration and instantly fires two standard UPnP commands (`SetAVTransportURI` followed by `Play`) to the speaker's local AVTransport port (`8091`). 

The speaker happily accepts the local command and begins playing your audio stream!

## Credits
https://github.com/sandervg/homeassistant-bose-soundtouch-bridge
