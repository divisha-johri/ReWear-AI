class UsagePrediction {
  final String status;
  final double currentCostPerWear;
  final double predictedCostPerWear30Days;
  final int totalWears;
  final int predictedWears;
  final String message;

  const UsagePrediction({
    required this.status,
    this.currentCostPerWear = 0.0,
    this.predictedCostPerWear30Days = 0.0,
    this.totalWears = 0,
    this.predictedWears = 0,
    this.message = '',
  });

  bool get hasEnoughData => status != 'not_enough_data';

  String get displayMessage {
    if (status == 'not_enough_data') {
      return 'Log more wears to unlock forecast';
    }

    return message.isNotEmpty
        ? message
        : 'Your 30-day usage forecast is ready.';
  }

  factory UsagePrediction.fromJson(Map<String, dynamic> json) {
    return UsagePrediction(
      status: (json['status'] ?? 'not_enough_data').toString(),
      currentCostPerWear:
          (json['current_cost_per_wear'] as num?)?.toDouble() ?? 0.0,
      predictedCostPerWear30Days:
          (json['predicted_cost_per_wear_30_days'] as num?)?.toDouble() ?? 0.0,
      totalWears: (json['total_wears'] as num?)?.toInt() ?? 0,
      predictedWears: (json['predicted_wears'] as num?)?.toInt() ?? 0,
      message: (json['message'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'status': status,
      'current_cost_per_wear': currentCostPerWear,
      'predicted_cost_per_wear_30_days': predictedCostPerWear30Days,
      'total_wears': totalWears,
      'predicted_wears': predictedWears,
      'message': message,
    };
  }
}
