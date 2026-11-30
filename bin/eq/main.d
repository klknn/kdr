import dplug.client;

import kdr.compat : forceCompatLink;
import kdr.eq.client : EqClient;

/// Entry point client subclassing EqClient with compile-time plugin info.
class EqClientWithInfo : EqClient {
  override PluginInfo buildPluginInfo() {
    forceCompatLink();
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!EqClientWithInfo);
