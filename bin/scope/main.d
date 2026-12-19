module main;

import dplug.core;
import dplug.client;
import kdr.scope_.client : ScopeClient;

class ScopePlugin : ScopeClient {
public:
  override PluginInfo buildPluginInfo() {
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!ScopePlugin);
