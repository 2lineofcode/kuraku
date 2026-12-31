import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../data/database/library_availability.dart';
import '../../utils/helper.dart';
import 'widget_style.dart';

/// Subtitle, mosaic and LTX chips for the top right corner of a video card.
class VideoMarkerBadges extends StatelessWidget {
  const VideoMarkerBadges(this.videoPath, {super.key});

  final String videoPath;

  @override
  Widget build(BuildContext context) => Obx(() => Padding(
    // Leaves room for the thumbnail's "Drive offline" icon.
    padding: EdgeInsets.only(top: LibraryAvailability.offline(videoPath) ? 32 : 4, right: 4),
    child: Column(crossAxisAlignment: CrossAxisAlignment.end, spacing: 3, children: [
      if (videoPath.isHasIdSub()) _badge('ID', Colors.blue.shade700, 'ID Sub'.tr),
      if (videoPath.isHasEnSub()) _badge('EN', Colors.purple.shade600, 'EN Sub'.tr),
      if (videoPath.isHasUncensored()) _badge('RM', Colors.red.shade600, 'Reduce Mosaic'.tr),
      if (videoPath.isLtx()) _badge('LTX', Colors.teal.shade700, 'LTX'),
    ]),
  ));

  Widget _badge(String label, Color color, String tooltip) => Tooltip(message: tooltip, child: Container(
    padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
    decoration: BoxDecoration(color: color.withAlpha(220), borderRadius: BorderRadius.circular(AppStyle.radius)),
    child: Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)),
  ));
}
