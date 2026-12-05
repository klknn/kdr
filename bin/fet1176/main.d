module main;

import dplug.core;
import dplug.client;
import kdr.fet1176.client : FetClient;

class Fet1176Plugin : FetClient {
public:
  override PluginInfo buildPluginInfo() {
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!Fet1176Plugin);
