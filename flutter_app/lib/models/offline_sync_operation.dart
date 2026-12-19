/// Target resource type for a queued offline operation.
enum SyncEntityType {
  wardrobeItem,
  outfit,
  wearLog;

  static SyncEntityType fromWire(String? value) {
    return SyncEntityType.values.firstWhere(
      (entry) => entry.name == value,
      orElse: () => SyncEntityType.wardrobeItem,
    );
  }
}

/// CRUD mutation type recorded in the persistent offline queue.
enum SyncOperationAction {
  create,
  update,
  delete;

  static SyncOperationAction fromWire(String? value) {
    return SyncOperationAction.values.firstWhere(
      (entry) => entry.name == value,
      orElse: () => SyncOperationAction.create,
    );
  }
}

/// Lifecycle state of a queued operation.
enum SyncOperationStatus {
  pending,
  conflict,
  failed;

  static SyncOperationStatus fromWire(String? value) {
    return SyncOperationStatus.values.firstWhere(
      (entry) => entry.name == value,
      orElse: () => SyncOperationStatus.pending,
    );
  }
}

/// Persistent representation of an offline wardrobe, outfit, or wear-log mutation.
class OfflineSyncOperation {
  final String operationId;
  final SyncEntityType entityType;
  final SyncOperationAction action;
  final String localId;
  final Map<String, dynamic> payload;
  final String? dedupKey;
  final DateTime createdAt;
  final DateTime updatedAt;
  final DateTime? nextRetryAt;
  final int retryCount;
  final int? lastStatusCode;
  final String? lastError;
  final SyncOperationStatus status;

  const OfflineSyncOperation({
    required this.operationId,
    required this.entityType,
    required this.action,
    required this.localId,
    this.payload = const {},
    this.dedupKey,
    required this.createdAt,
    required this.updatedAt,
    this.nextRetryAt,
    this.retryCount = 0,
    this.lastStatusCode,
    this.lastError,
    this.status = SyncOperationStatus.pending,
  });

  OfflineSyncOperation copyWith({
    String? operationId,
    SyncEntityType? entityType,
    SyncOperationAction? action,
    String? localId,
    Map<String, dynamic>? payload,
    String? dedupKey,
    bool clearDedupKey = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    DateTime? nextRetryAt,
    bool clearNextRetryAt = false,
    int? retryCount,
    int? lastStatusCode,
    bool clearLastStatusCode = false,
    String? lastError,
    bool clearLastError = false,
    SyncOperationStatus? status,
  }) {
    return OfflineSyncOperation(
      operationId: operationId ?? this.operationId,
      entityType: entityType ?? this.entityType,
      action: action ?? this.action,
      localId: localId ?? this.localId,
      payload: payload ?? Map<String, dynamic>.from(this.payload),
      dedupKey: clearDedupKey ? null : (dedupKey ?? this.dedupKey),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      nextRetryAt:
          clearNextRetryAt ? null : (nextRetryAt ?? this.nextRetryAt),
      retryCount: retryCount ?? this.retryCount,
      lastStatusCode: clearLastStatusCode
          ? null
          : (lastStatusCode ?? this.lastStatusCode),
      lastError: clearLastError ? null : (lastError ?? this.lastError),
      status: status ?? this.status,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'operation_id': operationId,
      'entity_type': entityType.name,
      'action': action.name,
      'local_id': localId,
      'payload': payload,
      if (dedupKey != null) 'dedup_key': dedupKey,
      'created_at': createdAt.toUtc().toIso8601String(),
      'updated_at': updatedAt.toUtc().toIso8601String(),
      if (nextRetryAt != null)
        'next_retry_at': nextRetryAt!.toUtc().toIso8601String(),
      'retry_count': retryCount,
      if (lastStatusCode != null) 'last_status_code': lastStatusCode,
      if (lastError != null) 'last_error': lastError,
      'status': status.name,
    };
  }

  factory OfflineSyncOperation.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    final parsedCreated = DateTime.tryParse(
          (json['created_at'] ?? '').toString(),
        ) ??
        DateTime.now().toUtc();
    final parsedUpdated = DateTime.tryParse(
          (json['updated_at'] ?? '').toString(),
        ) ??
        parsedCreated;
    final rawNextRetry = json['next_retry_at']?.toString();
    final parsedNextRetry =
        rawNextRetry != null && rawNextRetry.isNotEmpty
            ? DateTime.tryParse(rawNextRetry)
            : null;
    final rawRetry = json['retry_count'];
    final rawStatus = json['last_status_code'];

    return OfflineSyncOperation(
      operationId: (json['operation_id'] ?? '').toString(),
      entityType: SyncEntityType.fromWire(json['entity_type']?.toString()),
      action: SyncOperationAction.fromWire(json['action']?.toString()),
      localId: (json['local_id'] ?? '').toString(),
      payload: rawPayload is Map
          ? Map<String, dynamic>.from(rawPayload)
          : <String, dynamic>{},
      dedupKey: json['dedup_key']?.toString(),
      createdAt: parsedCreated,
      updatedAt: parsedUpdated,
      nextRetryAt: parsedNextRetry,
      retryCount: rawRetry is num
          ? rawRetry.toInt()
          : int.tryParse(rawRetry?.toString() ?? '') ?? 0,
      lastStatusCode: rawStatus is num
          ? rawStatus.toInt()
          : int.tryParse(rawStatus?.toString() ?? ''),
      lastError: json['last_error']?.toString(),
      status: SyncOperationStatus.fromWire(json['status']?.toString()),
    );
  }
}

/// Recorded conflict for an operation that could not be applied on the server.
class SyncConflict {
  final String operationId;
  final SyncEntityType entityType;
  final SyncOperationAction action;
  final String localId;
  final int statusCode;
  final String message;
  final DateTime occurredAt;

  const SyncConflict({
    required this.operationId,
    required this.entityType,
    required this.action,
    required this.localId,
    required this.statusCode,
    required this.message,
    required this.occurredAt,
  });

  Map<String, dynamic> toJson() {
    return {
      'operation_id': operationId,
      'entity_type': entityType.name,
      'action': action.name,
      'local_id': localId,
      'status_code': statusCode,
      'message': message,
      'occurred_at': occurredAt.toUtc().toIso8601String(),
    };
  }

  factory SyncConflict.fromJson(Map<String, dynamic> json) {
    final rawStatus = json['status_code'];
    return SyncConflict(
      operationId: (json['operation_id'] ?? '').toString(),
      entityType: SyncEntityType.fromWire(json['entity_type']?.toString()),
      action: SyncOperationAction.fromWire(json['action']?.toString()),
      localId: (json['local_id'] ?? '').toString(),
      statusCode: rawStatus is num
          ? rawStatus.toInt()
          : int.tryParse(rawStatus?.toString() ?? '') ?? 409,
      message: (json['message'] ?? 'Sync conflict').toString(),
      occurredAt: DateTime.tryParse((json['occurred_at'] ?? '').toString()) ??
          DateTime.now().toUtc(),
    );
  }
}

/// Summary returned after an `OfflineSyncService.syncAll` pass.
class SyncRunReport {
  final int syncedCount;
  final int failedRetryableCount;
  final int deferredByBackoffCount;
  final int exhaustedRetryCount;
  final int conflictCount;
  final int remainingPendingCount;
  final bool pausedDueToAuth;
  final Map<String, String> resolvedIds;
  final List<SyncConflict> conflicts;
  final List<OfflineSyncOperation> failedOperations;

  const SyncRunReport({
    this.syncedCount = 0,
    this.failedRetryableCount = 0,
    this.deferredByBackoffCount = 0,
    this.exhaustedRetryCount = 0,
    this.conflictCount = 0,
    this.remainingPendingCount = 0,
    this.pausedDueToAuth = false,
    this.resolvedIds = const {},
    this.conflicts = const [],
    this.failedOperations = const [],
  });

  bool get hasPendingWork => remainingPendingCount > 0;
}
