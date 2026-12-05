import dplug.client;

import kdr.compat : forceCompatLink;
import kdr.stereo.client : StereoClient;

/// Entry point client subclassing StereoClient with compile-time plugin info.
class StereoClientWithInfo : StereoClient {
  override PluginInfo buildPluginInfo() {
    forceCompatLink();
    static immutable info = parsePluginInfo(import("plugin.json"));
    return info;
  }
}

mixin(pluginEntryPoints!StereoClientWithInfo);
