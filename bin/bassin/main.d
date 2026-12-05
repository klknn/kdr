import dplug.client;

import kdr.compat : forceCompatLink;
import kdr.bassin.client : BassinClient;

/// Entry point client subclassing BassinClient with compile-time plugin info.
class BassinClientWithInfo : BassinClient {
  override PluginInfo buildPluginInfo() {
    forceCompatLink();
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!BassinClientWithInfo);
