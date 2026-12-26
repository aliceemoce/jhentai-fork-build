import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/utils/keyword_auto_download_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_tag_dialog_desktop_actions.dart';
import 'package:jhentai/src/widget/eh_tag_dialog_shared.dart';
import 'package:like_button/like_button.dart';

import '../database/database.dart';

class EHTagDialog extends StatefulWidget {
  final TagData tagData;
  final int gid;
  final String token;
  final String apikey;
  final EHTagVoteStatus? voteStatus;
  final OnTagVoted? onTagVoted;

  const EHTagDialog({
    Key? key,
    required this.tagData,
    required this.gid,
    required this.token,
    required this.apikey,
    this.voteStatus,
    this.onTagVoted,
  }) : super(key: key);

  @override
  _EHTagDialogState createState() => _EHTagDialogState();
}

class _EHTagDialogState extends State<EHTagDialog> with EHTagVoteLogicMixin<EHTagDialog> {
  final ScrollController scrollController = ScrollController();

  @override
  TagData get tagData => widget.tagData;

  @override
  int get gid => widget.gid;

  @override
  String get token => widget.token;

  @override
  String get apikey => widget.apikey;

  @override
  EHTagVoteStatus? get voteStatus => widget.voteStatus;

  @override
  OnTagVoted? get onTagVoted => widget.onTagVoted;

  @override
  void initState() {
    super.initState();
    initTagVoteState();
  }

  @override
  void dispose() {
    scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 400, maxHeight: 500),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            EHTagDialogHeader(tagData: tagData, showCloseButton: true),
            if (tagData.tagName != null)
              Flexible(child: EHTagDialogInfo(tagData: tagData, maxHeight: 300, scrollController: scrollController)),
            const Divider(height: 1),
            const SizedBox(height: 4),
            EHTagDialogDesktopActions(
              currentVote: currentVote,
              voteUpState: voteUpState,
              voteDownState: voteDownState,
              addWatchedTagState: addWatchedTagState,
              addHiddenTagState: addHiddenTagState,
              tagInfo: findOnlineTag(),
              onVoteUp: () => vote(isVotingUp: true),
              onVoteDown: () => vote(isVotingUp: false),
              onFollow: () {
                ({int tagSetNo, bool watched, bool hidden})? info = findOnlineTag();
                if (info != null) {
                  showTagEditDialog(tagSetNo: info.tagSetNo);
                } else {
                  handleAddTagToSet(watch: true);
                }
              },
              onHide: () {
                ({int tagSetNo, bool watched, bool hidden})? info = findOnlineTag();
                if (info != null) {
                  showTagEditDialog(tagSetNo: info.tagSetNo);
                } else {
                  handleAddTagToSet(watch: false);
                }
              },
              onGotoTagSets: gotoTagSets,
            ),

            /// fork-only actions: daily auto download / download all for this tag
            _buildForkExtraActions(),
          ],
        ),
      ),
    );
  }

  Widget _buildForkExtraActions() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
        children: [
          _buildAddToDailyAutoDownloadButton(),
          _buildDownloadAllForTagButton(),
        ],
      ),
    );
  }

  Widget _buildAddToDailyAutoDownloadButton() {
    final keyword = KeywordAutoDownloadUtil.buildTagSearchKeyword(tagData);
    final added = KeywordAutoDownloadUtil.containsKeyword(keyword);
    return Tooltip(
      message: added ? 'removeFromDailyAutoDownload'.tr : 'addToDailyAutoDownload'.tr,
      child: LikeButton(
        isLiked: added,
        likeBuilder: (bool liked) => Icon(
          Icons.download,
          size: UIConfig.tagDialogButtonSize,
          color: liked ? UIConfig.tagDialogLikedButtonColor(context) : UIConfig.tagDialogButtonColor(context),
        ),
        onTap: (_) async {
          final result = await _toggleDailyAutoDownload();
          if (mounted) {
            setState(() {});
          }
          return result;
        },
      ),
    );
  }

  Widget _buildDownloadAllForTagButton() {
    return Tooltip(
      message: 'downloadAllForTag'.tr,
      child: LikeButton(
        likeBuilder: (_) => Icon(
          Icons.cloud_download,
          size: UIConfig.tagDialogButtonSize,
          color: UIConfig.tagDialogButtonColor(context),
        ),
        onTap: (_) async {
          await _downloadAllForTag();
          return false;
        },
      ),
    );
  }

  Future<bool> _toggleDailyAutoDownload() async {
    final keyword = KeywordAutoDownloadUtil.buildTagSearchKeyword(tagData);
    final name = (tagData.tagName?.trim().isNotEmpty == true) ? tagData.tagName!.trim() : tagData.key;
    return KeywordAutoDownloadUtil.toggleKeywordInDailyAutoDownload(keyword: keyword, displayName: name);
  }

  Future<void> _downloadAllForTag() async {
    final keyword = KeywordAutoDownloadUtil.buildTagSearchKeyword(tagData);
    final name = (tagData.tagName?.trim().isNotEmpty == true) ? tagData.tagName!.trim() : tagData.key;

    backRoute();

    await KeywordAutoDownloadUtil.downloadAllMatchingKeyword(
      keyword: keyword,
      displayName: name,
      confirmTitleKey: 'downloadAllForTag',
      runningTitleKey: 'downloadAllForTagRunning',
      cancelledTitleKey: 'downloadAllForTagCancelled',
    );
  }
}
