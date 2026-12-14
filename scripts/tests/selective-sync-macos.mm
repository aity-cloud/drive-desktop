struct LegacyMacVersion
{
    static LegacyMacVersion current() { return {}; }
    int majorVersion() const { return 26; }
};

#include "selective-sync-style.h"

#include <AppKit/AppKit.h>
#include <QApplication>
#include <QDebug>
#include <QHeaderView>
#include <QStyleHints>
#include <QStyleOptionViewItem>
#include <QtTest/QTest>
#include <algorithm>
#include <cmath>

class FolderTree : public QTreeWidget
{
public:
    FolderTree()
    {
        setHeaderLabels({"Name", "Size"});
        header()->setSectionResizeMode(QHeaderView::ResizeToContents);
        resize(430, 180);
        addRow("Included", Qt::Checked);
        addRow("Excluded", Qt::Unchecked);
        addRow("Partial", Qt::PartiallyChecked);
    }

    QRect indicator(QTreeWidgetItem *item) const
    {
        QStyleOptionViewItem option;
        initViewItemOption(&option);
        option.rect = visualItemRect(item);
        option.features |= QStyleOptionViewItem::HasCheckIndicator;
        option.checkState = item->checkState(0);
        return style()->subElementRect(QStyle::SE_ItemViewItemCheckIndicator, &option, this);
    }

private:
    void addRow(const QString &label, Qt::CheckState state)
    {
        (new QTreeWidgetItem(this, {label, "0 B"}))->setCheckState(0, state);
    }
};

static double luminance(QRgb pixel)
{
    const auto linear = [](int channel) {
        const double s = channel / 255.0;
        return s <= 0.04045 ? s / 12.92 : std::pow((s + 0.055) / 1.055, 2.4);
    };
    return 0.2126 * linear(qRed(pixel)) + 0.7152 * linear(qGreen(pixel)) + 0.0722 * linear(qBlue(pixel));
}

static bool checkPaintAndClick(FolderTree &tree, const QString &name, const QString &path, bool expectPaint)
{
    tree.setWindowTitle(name);
    tree.show();
    if (!QTest::qWaitForWindowExposed(&tree) || !tree.grab().save(path))
        return false;

    const auto viewport = tree.viewport()->grab();
    const auto pixels = viewport.toImage();
    const auto scale = viewport.devicePixelRatio();
    QList<QImage> indicators;
    bool matches = true;
    for (int i = 0; i < tree.topLevelItemCount(); ++i) {
        auto *item = tree.topLevelItem(i);
        const auto rect = tree.indicator(item);
        const auto area = QRectF(rect.topLeft() * scale, rect.size() * scale).toAlignedRect();
        const auto backgroundPoint = QPoint(area.left() - 2, area.center().y());
        if (area.isEmpty() || !pixels.rect().contains(area) || !pixels.rect().contains(backgroundPoint))
            return false;
        auto crop = pixels.copy(area);
        const auto background = luminance(pixels.pixel(backgroundPoint)) + 0.05;
        int different = 0;
        int contrasting = 0;
        for (int y = 0; y < crop.height(); ++y) {
            for (int x = 0; x < crop.width(); ++x) {
                const auto color = luminance(crop.pixel(x, y)) + 0.05;
                different += color != background;
                contrasting += std::max(color, background) / std::min(color, background) >= 3.0;
            }
        }
        qInfo() << name << item->checkState(0) << rect << "non-background pixels:" << different
                << "pixels at 3:1 contrast:" << contrasting;
        matches &= expectPaint ? contrasting >= 8 * scale * scale : different == 0;
        indicators.append(crop);
    }
    const bool distinct = indicators[0] != indicators[1] && indicators[0] != indicators[2] && indicators[1] != indicators[2];
    auto *included = tree.topLevelItem(0);
    QTest::mouseClick(tree.viewport(), Qt::LeftButton, Qt::NoModifier, tree.indicator(included).center());
    const bool toggled = included->checkState(0) == Qt::Unchecked;
    qInfo() << name << "distinct states:" << distinct << "click unchecked:" << toggled;
    return matches && toggled && (!expectPaint || distinct);
}

int main(int argc, char **argv)
{
    QApplication app(argc, argv);
    const auto scheme = app.arguments().at(1);
    const auto evidence = app.arguments().at(2) + '/' + scheme;
    const bool dark = scheme == "dark";
    [NSApp setAppearance:[NSAppearance appearanceNamed:dark ? NSAppearanceNameDarkAqua : NSAppearanceNameAqua]];
    const auto wanted = dark ? Qt::ColorScheme::Dark : Qt::ColorScheme::Light;
    if (!QTest::qWaitFor([&] { return app.styleHints()->colorScheme() == wanted; }))
        qFatal("Requested appearance did not reach Qt");
    if (QOperatingSystemVersion::current().majorVersion() < 27 || app.style()->name() != "macos"
        || qVersion() != QByteArrayView(QT_VERSION_STR)) {
        qFatal("Requires macOS 27 or later, the Cocoa style and headers matching the artifact Qt runtime");
    }
    qInfo() << scheme << "Qt" << qVersion() << "app style" << app.style()->name();

    FolderTree legacy;
    const auto *legacyStyle = legacy.style();
    styleFolderTreeOnLegacyMac(&legacy);
    if (legacy.style() != legacyStyle)
        qFatal("macOS 26 guard replaced the native style");

    FolderTree custom;
    auto *customStyle = QStyleFactory::create("Fusion");
    if (!customStyle)
        qFatal("Fusion is unavailable");
    customStyle->setParent(&custom);
    custom.setStyle(customStyle);
    styleFolderTree(&custom);
    if (custom.style() != customStyle)
        qFatal("Non-native guard replaced the existing custom style");
    qInfo() << scheme << "macOS 26 (simulated) and custom style guards passed";

    FolderTree baseline;
    if (!checkPaintAndClick(baseline, scheme + " native", evidence + "-native.png", false))
        qFatal("Expected the native style to paint no checkbox pixels while remaining clickable");
    baseline.close();

    FolderTree candidate;
    styleFolderTree(&candidate);
    if (candidate.style() == app.style() || app.style()->name() != "macos"
        || !checkPaintAndClick(candidate, scheme + " candidate", evidence + "-candidate.png", true)) {
        qCritical("Expected the candidate tree alone to paint three distinct, contrasting, clickable checkbox states");
        return 1;
    }
}
