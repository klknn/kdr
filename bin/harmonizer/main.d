import dplug.client;

import kdr.harmonizer.client : HarmonizerClient;

class ClientWithInfo : HarmonizerClient {
  override PluginInfo buildPluginInfo() {
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!ClientWithInfo);
