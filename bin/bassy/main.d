import dplug.client;

import kdr.compat : forceCompatLink;
import kdr.bassy.client : BassyClient;

/// Entry point client subclassing BassyClient with compile-time plugin info.
class BassyClientWithInfo : BassyClient {
  override PluginInfo buildPluginInfo() {
    forceCompatLink();
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!BassyClientWithInfo);
