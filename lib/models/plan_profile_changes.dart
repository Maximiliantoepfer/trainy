import 'cardio.dart';
import 'training_profile.dart';
import 'training_program.dart';

/// Confirmed answers that belong to one plan draft until it is applied.
/// A null sport means its saved profile must be left alone.
class PlanProfileChanges {
  const PlanProfileChanges({this.user, this.places, this.running});

  final UserTrainingProfile? user;
  final List<TrainingProfileRecord>? places;
  final AthleteRunningProfile? running;

  Map<String, dynamic> toJson() => {
    if (user != null) 'user': user!.toJson(),
    if (places != null)
      'places': [
        for (final place in places!)
          {
            'id': place.id,
            'name': place.name,
            'equipment': place.equipmentCodes.toList()..sort(),
            'archived': place.isArchived,
            'order': place.sortOrder,
            'created': place.createdAtUtc.toUtc().toIso8601String(),
            'updated': place.updatedAtUtc.toUtc().toIso8601String(),
          },
      ],
    if (running != null) 'running': running!.toJson(),
  };

  factory PlanProfileChanges.fromJson(Map<String, dynamic> json) =>
      PlanProfileChanges(
        user:
            json['user'] == null
                ? null
                : UserTrainingProfile.fromJson(
                  Map<String, dynamic>.from(json['user'] as Map),
                ),
        places:
            json['places'] == null
                ? null
                : [
                  for (final place in json['places'] as List)
                    TrainingProfileRecord(
                      id: place['id'] as String,
                      name: place['name'] as String,
                      equipmentCodes: Set<String>.from(
                        place['equipment'] as List,
                      ),
                      isArchived: place['archived'] == true,
                      sortOrder: place['order'] as int? ?? 0,
                      createdAtUtc: DateTime.parse(place['created'] as String),
                      updatedAtUtc: DateTime.parse(place['updated'] as String),
                    ),
                ],
        running:
            json['running'] == null
                ? null
                : AthleteRunningProfile.fromJson(
                  Map<String, dynamic>.from(json['running'] as Map),
                ),
      );
}
