class FlightLogEntry {
  final String id;
  final DateTime timestamp;
  final int durationSeconds;
  final double maxAltitudeMeters;
  final double maxDistanceMeters;
  final double lastLatitude;
  final double lastLongitude;
  final String modeName;

  const FlightLogEntry({
    required this.id,
    required this.timestamp,
    required this.durationSeconds,
    required this.maxAltitudeMeters,
    required this.maxDistanceMeters,
    required this.lastLatitude,
    required this.lastLongitude,
    required this.modeName,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'timestamp': timestamp.toIso8601String(),
        'durationSeconds': durationSeconds,
        'maxAltitudeMeters': maxAltitudeMeters,
        'maxDistanceMeters': maxDistanceMeters,
        'lastLatitude': lastLatitude,
        'lastLongitude': lastLongitude,
        'modeName': modeName,
      };

  factory FlightLogEntry.fromJson(Map<String, dynamic> json) => FlightLogEntry(
        id: json['id'] as String,
        timestamp: DateTime.parse(json['timestamp'] as String),
        durationSeconds: json['durationSeconds'] as int,
        maxAltitudeMeters: (json['maxAltitudeMeters'] as num).toDouble(),
        maxDistanceMeters: (json['maxDistanceMeters'] as num).toDouble(),
        lastLatitude: (json['lastLatitude'] as num).toDouble(),
        lastLongitude: (json['lastLongitude'] as num).toDouble(),
        modeName: json['modeName'] as String,
      );
}

enum MediaType { photo, video }

class CapturedMediaItem {
  final String id;
  final String title;
  final MediaType type;
  final DateTime createdAt;
  final int durationSeconds;
  final bool isFavorite;
  final String resolution;

  const CapturedMediaItem({
    required this.id,
    required this.title,
    required this.type,
    required this.createdAt,
    this.durationSeconds = 0,
    this.isFavorite = false,
    this.resolution = '1080p',
  });

  CapturedMediaItem copyWith({bool? isFavorite}) {
    return CapturedMediaItem(
      id: id,
      title: title,
      type: type,
      createdAt: createdAt,
      durationSeconds: durationSeconds,
      isFavorite: isFavorite ?? this.isFavorite,
      resolution: resolution,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'type': type.name,
        'createdAt': createdAt.toIso8601String(),
        'durationSeconds': durationSeconds,
        'isFavorite': isFavorite,
        'resolution': resolution,
      };

  factory CapturedMediaItem.fromJson(Map<String, dynamic> json) =>
      CapturedMediaItem(
        id: json['id'] as String,
        title: json['title'] as String,
        type: json['type'] == 'video' ? MediaType.video : MediaType.photo,
        createdAt: DateTime.parse(json['createdAt'] as String),
        durationSeconds: json['durationSeconds'] as int? ?? 0,
        isFavorite: json['isFavorite'] as bool? ?? false,
        resolution: json['resolution'] as String? ?? '1080p',
      );
}
