import 'package:flutter/cupertino.dart';
import 'package:jhentai/src/database/database.dart';

enum EHTagStatus { confidence, skepticism, incorrect }

enum EHTagVoteStatus { none, up, down }

class GalleryTag {
  Color? color;
  Color? backgroundColor;
  TagData tagData;
  EHTagStatus? tagStatus;
  EHTagVoteStatus? voteStatus;

  /// 由标题首括号推导出的等效作者标签（站点本身没有 artist/group 标签），
  /// 不是站点上的真实标签：不参与投票、点击按关键词搜索。
  bool isEquivalent;

  GalleryTag({
    this.color,
    this.backgroundColor,
    required this.tagData,
    this.tagStatus,
    this.voteStatus,
    this.isEquivalent = false,
  });

  Map<String, dynamic> toJson() {
    return {
      'color': color?.toARGB32(),
      'backgroundColor': backgroundColor?.toARGB32(),
      'tagData': tagData.toJson()..removeWhere((key, value) => value == null),
      'tagStatus': tagStatus?.index,
      'voteStatus': voteStatus?.index,
      if (isEquivalent) 'isEquivalent': true,
    }..removeWhere((key, value) => value == null);
  }

  factory GalleryTag.fromJson(Map<String, dynamic> map) {
    return GalleryTag(
      color: map['color'] == null ? null : Color(map['color']),
      backgroundColor: map['backgroundColor'] == null ? null : Color(map['backgroundColor']),
      tagData: TagData.fromJson(map['tagData']),
      tagStatus: map['tagStatus'] == null ? null : EHTagStatus.values[map['tagStatus']],
      voteStatus: EHTagVoteStatus.values[map['voteStatus'] ?? EHTagVoteStatus.none.index],
      isEquivalent: map['isEquivalent'] == true,
    );
  }

  @override
  String toString() {
    return 'GalleryTag{color: $color, backgroundColor: $backgroundColor, tagData: $tagData, tagStatus: $tagStatus, voteStatus: $voteStatus, isEquivalent: $isEquivalent}';
  }

  GalleryTag copyWith({
    Color? color,
    Color? backgroundColor,
    TagData? tagData,
    EHTagStatus? tagStatus,
    EHTagVoteStatus? voteStatus,
    bool? isEquivalent,
  }) {
    return GalleryTag(
      color: color ?? this.color,
      backgroundColor: backgroundColor ?? this.backgroundColor,
      tagData: tagData ?? this.tagData,
      tagStatus: tagStatus ?? this.tagStatus,
      voteStatus: voteStatus ?? this.voteStatus,
      isEquivalent: isEquivalent ?? this.isEquivalent,
    );
  }
}
