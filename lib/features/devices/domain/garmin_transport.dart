enum GarminConnectionMode { wireless, tethered }

/// Identifies a specific native SDK instance within the current process.
typedef GarminTransportSession = ({GarminConnectionMode mode, int generation});

/// Raw SDK identity paired with its transport namespace.
typedef GarminTransportTarget = ({
  GarminConnectionMode mode,
  String rawDeviceId,
});
