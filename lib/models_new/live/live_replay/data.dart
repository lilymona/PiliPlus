class LiveReplayListData {
  LiveReplayListData({this.replayInfo});

  final List<LiveReplayItem>? replayInfo;

  factory LiveReplayListData.fromJson(Map<String, dynamic> json) =>
      LiveReplayListData(
        replayInfo: (json['replay_info'] as List?)
            ?.map(
              (e) => LiveReplayItem.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      );
}

class LiveReplayStreamData {
  LiveReplayStreamData({this.list});

  final List<LiveReplayStream>? list;

  factory LiveReplayStreamData.fromJson(Map<String, dynamic> json) =>
      LiveReplayStreamData(
        list: (json['list'] as List?)
            ?.map(
              (e) => LiveReplayStream.fromJson(e as Map<String, dynamic>),
            )
            .toList(),
      );
}

class LiveReplayStream {
  LiveReplayStream({
    this.startTime,
    this.endTime,
    this.stream,
    this.type,
  });

  final int? startTime;
  final int? endTime;
  final String? stream;
  final int? type;

  factory LiveReplayStream.fromJson(Map<String, dynamic> json) =>
      LiveReplayStream(
        startTime: json['start_time'] as int?,
        endTime: json['end_time'] as int?,
        stream: json['stream'] as String?,
        type: json['type'] as int?,
      );
}

class LiveReplayItem {
  LiveReplayItem({
    this.replayId,
    this.title,
    this.cover,
    this.liveTime,
    this.duration,
    this.replayStatus,
    this.roomId,
    this.liveKey,
    this.startTime,
    this.endTime,
  });

  final int? replayId;
  final String? title;
  final String? cover;
  final int? liveTime;
  final int? duration;
  final int? replayStatus;
  final int? roomId;
  final String? liveKey;
  final int? startTime;
  final int? endTime;

  factory LiveReplayItem.fromJson(Map<String, dynamic> json) {
    final liveInfo =
        json['live_info'] as Map<String, dynamic>? ?? <String, dynamic>{};
    final videoInfo =
        json['video_info'] as Map<String, dynamic>? ?? <String, dynamic>{};
    return LiveReplayItem(
      replayId: json['replay_id'] as int?,
      title: liveInfo['title'] as String?,
      cover: liveInfo['cover'] as String?,
      liveTime: liveInfo['live_time'] as int?,
      duration: videoInfo['duration'] as int?,
      replayStatus: videoInfo['replay_status'] as int?,
      roomId: json['room_id'] as int?,
      liveKey: json['live_key'] as String?,
      startTime: json['start_time'] as int?,
      endTime: json['end_time'] as int?,
    );
  }
}
