//
//  StackColumnSplitter.swift
//  Finova
//
//  Arthur's balanced layout for inner screens on the open iPhone Duo: a page built as one vertical
//  stack of sections splits into two columns, the first sections on the left and the rest on the
//  right. The split point is the one that makes the two columns closest in height.
//
//  Only the open Duo splits (`LayoutMetrics.showsOneCard`). An iPhone and an iPad keep the single
//  column exactly as before.
//

import UIKit

final class StackColumnSplitter {
  private weak var stack: UIStackView?
  /// The page's sections, in order. Each section (a header and its card, for example) stays whole
  /// in one column.
  private let sections: [[UIView]]
  private let leftColumn = StackColumnSplitter.makeColumn()
  private let rightColumn = StackColumnSplitter.makeColumn()
  private let phoneAxis: NSLayoutConstraint.Axis
  private let phoneAlignment: UIStackView.Alignment
  private let phoneDistribution: UIStackView.Distribution
  private let phoneSpacing: CGFloat
  /// Custom gaps the page set between its rows; kept in both layouts.
  private var customSpacing: [ObjectIdentifier: CGFloat] = [:]
  private(set) var isSplit = false

  init(stack: UIStackView, sections: [[UIView]]) {
    self.stack = stack
    self.sections = sections.filter { !$0.isEmpty }
    phoneAxis = stack.axis
    phoneAlignment = stack.alignment
    phoneDistribution = stack.distribution
    phoneSpacing = stack.spacing
    for view in sections.joined() {
      let gap = stack.customSpacing(after: view)
      if gap != UIStackView.spacingUseDefault, gap != UIStackView.spacingUseSystem {
        customSpacing[ObjectIdentifier(view)] = gap
      }
    }
    leftColumn.spacing = phoneSpacing
    rightColumn.spacing = phoneSpacing
  }

  /// Cuts the stack's current rows into sections: a new section starts at each view in
  /// `sectionStarts` (the section headers). Rows above the first header form their own section.
  convenience init(stack: UIStackView, sectionStarts: [UIView]) {
    let starts = Set(sectionStarts.map(ObjectIdentifier.init))
    var sections: [[UIView]] = [[]]
    for view in stack.arrangedSubviews {
      if starts.contains(ObjectIdentifier(view)), !(sections.last?.isEmpty ?? true) {
        sections.append([])
      }
      sections[sections.count - 1].append(view)
    }
    self.init(stack: stack, sections: sections)
  }

  /// Call from the page's `layoutSubviews`. Splits or joins the columns when the width crosses the
  /// open-Duo rule; does nothing otherwise.
  func update(for view: UIView) {
    let split = LayoutMetrics.showsOneCard(
      width: view.bounds.width, idiom: view.traitCollection.userInterfaceIdiom)
    guard split != isSplit, let stack else { return }
    isSplit = split
    let all = Array(sections.joined())
    all.forEach { $0.removeFromSuperview() }

    if split {
      // The stack may not have its width yet on the first pass; the page's width less its margins is
      // close enough to weigh the sections.
      let stackWidth = stack.bounds.width > 0 ? stack.bounds.width : view.bounds.width - 2 * Metrics.spacing4
      let columnWidth = (stackWidth - LayoutMetrics.columnGap) / 2
      let leftCount = Self.balancedSplit(heights: sections.map { Self.height(of: $0, width: columnWidth) })
      stack.axis = .horizontal
      stack.alignment = .top
      stack.distribution = .fillEqually
      stack.spacing = LayoutMetrics.columnGap
      stack.addArrangedSubview(leftColumn)
      stack.addArrangedSubview(rightColumn)
      fill(leftColumn, with: Array(sections[..<leftCount].joined()))
      fill(rightColumn, with: Array(sections[leftCount...].joined()))
    } else {
      leftColumn.removeFromSuperview()
      rightColumn.removeFromSuperview()
      stack.axis = phoneAxis
      stack.alignment = phoneAlignment
      stack.distribution = phoneDistribution
      stack.spacing = phoneSpacing
      fill(stack, with: all)
    }
  }

  private func fill(_ column: UIStackView, with views: [UIView]) {
    for view in views {
      column.addArrangedSubview(view)
      if let gap = customSpacing[ObjectIdentifier(view)] {
        column.setCustomSpacing(gap, after: view)
      }
    }
  }

  /// How many sections go on the left: at least one on each side, and the two columns as close in
  /// height as the order allows.
  static func balancedSplit(heights: [CGFloat]) -> Int {
    guard heights.count > 1 else { return heights.count }
    let total = heights.reduce(0, +)
    var best = 1
    var bestGap = CGFloat.greatestFiniteMagnitude
    var left: CGFloat = 0
    for count in 1..<heights.count {
      left += heights[count - 1]
      let gap = abs(left - (total - left))
      if gap < bestGap {
        bestGap = gap
        best = count
      }
    }
    return best
  }

  private static func height(of section: [UIView], width: CGFloat) -> CGFloat {
    section.filter { !$0.isHidden }.reduce(0) { sum, view in
      sum + view.systemLayoutSizeFitting(
        CGSize(width: max(width, 1), height: UIView.layoutFittingCompressedSize.height),
        withHorizontalFittingPriority: .required,
        verticalFittingPriority: .fittingSizeLevel
      ).height
    }
  }

  private static func makeColumn() -> UIStackView {
    let column = UIStackView()
    column.axis = .vertical
    column.translatesAutoresizingMaskIntoConstraints = false
    return column
  }
}
