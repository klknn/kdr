module main;

import dplug.core;
import dplug.client;
import kdr.maximizer.client : MaximizerClient;

class MaximizerPlugin : MaximizerClient {
public:
  override PluginInfo buildPluginInfo() {
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!MaximizerPlugin);
