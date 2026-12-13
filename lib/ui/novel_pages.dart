import 'dart:math' show min;

import 'package:flutter/material.dart';

/// 轻小说分页引擎。
///
/// 按可用宽高把一章正文切成若干页：段落在页边界处切开，续页不重复段首缩进。
/// 排版与设计稿一致——段间留白、不缩进、两端对齐，所以测量和渲染用的是同一份
/// 纯文本（首行缩进那种 `WidgetSpan` 没法参与 [TextPainter] 的行度量，见
/// 2026-11-05 的测量实验）。
///
/// 插图按出现顺序占据一个整页高度的槽位，不跨页切断。

/// 一页的内容。
class NovelPage {
  const NovelPage(this.blocks, {this.hasHeader = false});

  final List<NovelBlock> blocks;
  final bool hasHeader;

  bool get isEmpty => blocks.isEmpty;

  int get contentLength => blocks.fold(hasHeader ? 1 : 0, (total, block) => total + (block is NovelTextBlock ? block.text.length : 1));
}

/// 页内的一段内容：正文片段或插图。
sealed class NovelBlock {
  const NovelBlock();
}

class NovelTextBlock extends NovelBlock {
  const NovelTextBlock(this.text, {required this.paragraphStart, required this.paragraphEnd});

  final String text;

  /// 这一段是不是某一段落的开头（只有段落开头的片段需要和上一段留空）。
  final bool paragraphStart;

  /// 这一段是不是某一段落的结尾（后面要不要留段间距）。
  final bool paragraphEnd;
}

class NovelImageBlock extends NovelBlock {
  const NovelImageBlock(this.url);

  final String url;
}

/// 章末卡片（下一章、加入书架）：占一个固定高度，避免分页算完之后被裁掉。
class NovelEndBlock extends NovelBlock {
  const NovelEndBlock({this.height = 132});

  final double height;
}

/// 插图占位高度：宽度 × 这个比例。真实高度要等图片解码，分页不能等，
/// 所以统一按竖版插图的常见比例留位，图片用 contain 居中放在里面。
const kNovelImageRatio = 1.3;
const kNovelImageGap = 18.0;

double novelImageHeight(double width, double availableHeight) => min(width * kNovelImageRatio, availableHeight);

/// 把 [blocks]（[String] 段落或 [NovelImageBlock]）切成页。
///
/// [style] 必须和渲染时完全一致（含 fontSize / height / letterSpacing），
/// [width] 是正文可用宽度（已扣掉左右内边距），[height] 是可用高度。
List<NovelPage> paginateNovel(
  List<Object> blocks, {
  required TextStyle style,
  required double width,
  required double height,
  double headerHeight = 0,
  TextScaler textScaler = TextScaler.noScaling,
}) {
  if (width <= 0 || height <= 0) return const [];

  final pages = <NovelPage>[];
  var current = <NovelBlock>[];
  var left = height - headerHeight;

  void flush() {
    if (current.isEmpty && left == height) return;
    pages.add(NovelPage(current, hasHeader: pages.isEmpty && headerHeight > 0));
    current = <NovelBlock>[];
    left = height;
  }

  // 段间距：与设计稿的 1.2em 接近，按字号算，随字号缩放。
  final gap = (style.fontSize ?? 18) * .9;

  for (final block in blocks) {
    if (block is NovelEndBlock) {
      // 章末卡片：放不下就单独起一页，保证按钮不被裁掉。
      if (left < height && left < block.height) flush();
      current.add(block);
      left -= block.height;
      if (left <= 0) flush();
      continue;
    }
    if (block is NovelImageBlock) {
      final fullHeight = novelImageHeight(width, height);
      final minHeight = current.isEmpty ? min(96.0, fullHeight) : fullHeight;
      if (left < minHeight) flush();
      current.add(block);
      left -= novelImageHeight(width, left) + kNovelImageGap;
      if (left <= 0) flush();
      continue;
    }
    if (block is! String || block.trim().isEmpty) continue;

    // 对整段只执行一次 TextPainter.layout，随后在线性遍历行高时直接按行累加切页，
    // 把长段落跨 K 页时的复杂度从 O(K^2) 降到 O(1) 次 layout。
    final tp = TextPainter(
      text: TextSpan(text: block, style: style),
      textDirection: TextDirection.ltr,
      textAlign: TextAlign.justify,
      textScaler: textScaler,
    )..layout(maxWidth: width);

    final lines = tp.computeLineMetrics();
    if (lines.isEmpty) {
      tp.dispose();
      continue;
    }

    var startOffset = 0;
    var accTop = 0.0;
    var lineIdx = 0;
    var first = true;
    while (lineIdx < lines.length) {
      var used = 0.0;
      var endLine = lineIdx - 1;
      for (var i = lineIdx; i < lines.length; i++) {
        final h = lines[i].height;
        if (used + h > left + .01) break;
        used += h;
        endLine = i;
      }

      if (endLine < lineIdx) {
        // 这一页连下一行都放不下：换页重来。
        if (left < height) {
          flush();
          continue;
        }
        // 单行高度大于整页高度的极端情况：至少推进一行避免死循环。
        used = lines[lineIdx].height;
        endLine = lineIdx;
      }

      accTop += used;
      final isLastLine = endLine == lines.length - 1;
      int endOffset;
      if (isLastLine) {
        endOffset = block.length;
      } else {
        // 下一行顶边 + 0.5px，取下一行行首的字符偏移。
        endOffset = tp.getPositionForOffset(Offset(0, accTop + .5)).offset.clamp(startOffset, block.length);
        if (endOffset <= startOffset) {
          // 防御：若因异常字形偏移未前进，强制结束本段避免死循环。
          endOffset = block.length;
        }
      }

      final piece = block.substring(startOffset, endOffset);
      final ends = endOffset >= block.length;
      current.add(NovelTextBlock(piece, paragraphStart: first, paragraphEnd: ends));
      left -= used;
      startOffset = endOffset;
      lineIdx = endLine + 1;
      first = false;

      if (!ends) {
        flush();
      } else {
        if (left > 0) {
          left -= gap;
          if (left <= 0) flush();
        }
        break;
      }
    }
    tp.dispose();
  }
  flush();
  return pages;
}

/// 把一章正文和插图整理成分页输入：解析时用 `[插图]` 占位，这里按顺序换成图片。
List<Object> novelBlocksOf(List<String> paragraphs, List<String> images) {
  final out = <Object>[];
  var i = 0;
  for (final p in paragraphs) {
    if (p == kNovelImagePlaceholder && i < images.length) {
      out.add(NovelImageBlock(images[i++]));
    } else if (p != kNovelImagePlaceholder) {
      out.add(p);
    }
  }
  return out;
}

/// 解析器给插图留的占位段落。
const kNovelImagePlaceholder = '[插图]';
