import 'package:latlong2/latlong.dart';

enum WaypointHeadingMode { followCourse, facePoi, manual }

class WaypointItem {
  final int index;
  final LatLng position;
  final double altitudeMeters;
  final int hoverSeconds;
  final double gimbalTiltDeg;
  final WaypointHeadingMode headingMode;

  const WaypointItem({
    required this.index,
    required this.position,
    this.altitudeMeters = 30.0,
    this.hoverSeconds = 2,
    this.gimbalTiltDeg = -15.0,
    this.headingMode = WaypointHeadingMode.followCourse,
  });

  WaypointItem copyWith({
    int? index,
    LatLng? position,
    double? altitudeMeters,
    int? hoverSeconds,
    double? gimbalTiltDeg,
    WaypointHeadingMode? headingMode,
  }) {
    return WaypointItem(
      index: index ?? this.index,
      position: position ?? this.position,
      altitudeMeters: altitudeMeters ?? this.altitudeMeters,
      hoverSeconds: hoverSeconds ?? this.hoverSeconds,
      gimbalTiltDeg: gimbalTiltDeg ?? this.gimbalTiltDeg,
      headingMode: headingMode ?? this.headingMode,
    );
  }
}
