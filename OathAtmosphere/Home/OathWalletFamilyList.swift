import SwiftUI
import UIKit
import OathDatabase

/// Native wallet list with row selection, swipe actions and individual deletion.
struct OathWalletFamilyList<Row: View, Footer: View>: UIViewControllerRepresentable {
    let tree: WalletTree
    let editing: Bool
    let enabled: Bool
    var allowsSelectionWhileEditing = false
    let deleteTitle: String
    let onDelete: (String) -> Void
    let onSelect: (String) -> Void
    var contextMenu: (String) -> UIMenu? = { _ in nil }
    @ViewBuilder let row: (WalletTree.Row) -> Row
    @ViewBuilder let footer: () -> Footer

    func makeUIViewController(context: Context) -> UIViewController {
        WalletFamilyController(configuration: configuration(context))
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        (controller as? WalletFamilyController)?.update(configuration(context))
    }

    private func configuration(_ context: Context) -> WalletFamilyController.Configuration {
        .init(tree: tree, editing: editing, enabled: enabled, allowsSelectionWhileEditing: allowsSelectionWhileEditing, deleteTitle: deleteTitle,
              reduceMotion: context.environment.accessibilityReduceMotion, onDelete: onDelete, onSelect: onSelect,
              contextMenu: contextMenu,
              heading: { category, divider in AnyView(OathWalletSectionHeader(category: category,
                title: context.environment.oathLocalizer.text(category.titleKey), showsDivider: divider)
                .environment(\.locale, context.environment.locale)
                .environment(\.layoutDirection, context.environment.layoutDirection)
                .environment(\.dynamicTypeSize, context.environment.dynamicTypeSize)
                .environment(\.colorScheme, context.environment.colorScheme)) },
              row: { entry in AnyView(row(entry)
                .environment(\.locale, context.environment.locale)
                .environment(\.layoutDirection, context.environment.layoutDirection)
                .environment(\.dynamicTypeSize, context.environment.dynamicTypeSize)
                .environment(\.colorScheme, context.environment.colorScheme)
                .environment(\.isEnabled, context.environment.isEnabled && enabled)) },
              footer: AnyView(footer()
                .environment(\.locale, context.environment.locale)
                .environment(\.layoutDirection, context.environment.layoutDirection)
                .environment(\.dynamicTypeSize, context.environment.dynamicTypeSize)
                .environment(\.colorScheme, context.environment.colorScheme)
                .environment(\.isEnabled, context.environment.isEnabled && enabled)))
    }
}

private final class WalletFamilyController: UICollectionViewController {
    struct Configuration {
        let tree: WalletTree
        let editing: Bool
        let enabled: Bool
        let allowsSelectionWhileEditing: Bool
        let deleteTitle: String
        let reduceMotion: Bool
        let onDelete: (String) -> Void
        let onSelect: (String) -> Void
        let contextMenu: (String) -> UIMenu?
        let heading: (WalletListCategory, Bool) -> AnyView
        let row: (WalletTree.Row) -> AnyView
        let footer: AnyView
    }
    private enum Section: Hashable { case wallets(WalletListCategory), actions }
    private enum Item: Hashable { case heading(WalletListCategory), wallet(String), actions }
    private var configuration: Configuration
    private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
    private var entries: [String: WalletTree.Row] = [:]
    private var refreshScheduled = false
    private var needsRefresh = false
    private var deferredSwipeRefresh = false

    init(configuration: Configuration) {
        self.configuration = configuration
        super.init(collectionViewLayout: UICollectionViewLayout())
        installsStandardGestureForInteractiveMovement = false
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        super.viewDidLoad()
        var layout = UICollectionLayoutListConfiguration(appearance: .plain)
        layout.showsSeparators = false
        layout.backgroundColor = .clear
        layout.trailingSwipeActionsConfigurationProvider = { [weak self] path in
            guard let self, self.configuration.enabled,
                  case let .wallet(id) = self.dataSource.itemIdentifier(for: path) else { return nil }
            let action = UIContextualAction(style: .destructive, title: self.configuration.deleteTitle) { [weak self] _, _, completion in
                // Authentication and confirmation still belong to the existing
                // removal flow. A swipe never deletes a family or removes a row optimistically.
                self?.configuration.onDelete(id)
                completion(false)
            }
            let actions = UISwipeActionsConfiguration(actions: [action])
            actions.performsFirstActionWithFullSwipe = false
            return actions
        }
        collectionView.setCollectionViewLayout(UICollectionViewCompositionalLayout.list(using: layout), animated: false)
        collectionView.backgroundColor = .clear
        collectionView.contentInset.top = 12
        collectionView.accessibilityIdentifier = "settings.wallets.list"
        collectionView.dragInteractionEnabled = false
        let registration = UICollectionView.CellRegistration<WalletFamilyCell, Item> { [weak self] cell, _, item in
            cell.onSwipeEnded = { [weak self] in
                guard let self, self.deferredSwipeRefresh else { return }
                self.needsRefresh = true
                self.scheduleRefresh()
            }
            self?.configure(cell, item: item)
        }
        dataSource = .init(collectionView: collectionView) { view, path, item in
            view.dequeueConfiguredReusableCell(using: registration, for: path, item: item)
        }
        refresh(animated: false)
    }

    func update(_ configuration: Configuration) {
        self.configuration = configuration
        loadViewIfNeeded()
        needsRefresh = true
        scheduleRefresh()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard dataSource != nil else { return }
        if needsRefresh { scheduleRefresh() }
    }

    private func scheduleRefresh() {
        guard !refreshScheduled, !collectionView.hasUncommittedUpdates else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.refreshScheduled = false
            guard !self.collectionView.hasUncommittedUpdates else { return }
            self.refresh(animated: !self.configuration.reduceMotion)
        }
    }

    private func refresh(animated: Bool) {
        needsRefresh = false
        deferredSwipeRefresh = false
        entries = Dictionary(uniqueKeysWithValues: configuration.tree.rows.map { ($0.id, $0) })
        collectionView.isUserInteractionEnabled = configuration.enabled
        collectionView.allowsSelectionDuringEditing = configuration.allowsSelectionWhileEditing
        if collectionView.isEditing != configuration.editing {
            collectionView.isEditing = configuration.editing
        }
        var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
        for section in configuration.tree.sections {
            let id = Section.wallets(section.category)
            snapshot.appendSections([id])
            snapshot.appendItems([.heading(section.category)] + section.wallets.map { .wallet($0.id) }, toSection: id)
        }
        snapshot.appendSections([.actions])
        snapshot.appendItems([.actions], toSection: .actions)
        let previous = dataSource.snapshot()
        let structureChanged = previous.sectionIdentifiers != snapshot.sectionIdentifiers
            || previous.itemIdentifiers != snapshot.itemIdentifiers
            || snapshot.itemIdentifiers.contains {
                previous.sectionIdentifier(containingItem: $0) != snapshot.sectionIdentifier(containingItem: $0)
            }
        if structureChanged {
            let removedItems = Set(previous.itemIdentifiers).subtracting(snapshot.itemIdentifiers)
            if !removedItems.isEmpty {
                // A committed removal must not animate the old row through the
                // hierarchy or anchor the viewport to the actions at the bottom.
                // Keep the current position, clamped only if the list got shorter.
                let offset = collectionView.contentOffset
                UIView.performWithoutAnimation {
                    dataSource.apply(snapshot, animatingDifferences: false)
                    collectionView.layoutIfNeeded()
                    let minimumY = -collectionView.adjustedContentInset.top
                    let maximumY = max(minimumY, collectionView.contentSize.height
                        - collectionView.bounds.height + collectionView.adjustedContentInset.bottom)
                    collectionView.setContentOffset(CGPoint(x: offset.x,
                        y: min(maximumY, max(minimumY, offset.y))), animated: false)
                }
            } else {
                dataSource.apply(snapshot, animatingDifferences: animated)
            }
        }
        // Reconfigure visible content without changing identities or selection.
        for path in collectionView.indexPathsForVisibleItems {
            if let cell = collectionView.cellForItem(at: path) as? UICollectionViewListCell,
               let item = dataSource.itemIdentifier(for: path) {
                // Replacing UIHostingConfiguration/accessories while UIKit is
                // tracking a swipe action rebuilds its content under the finger.
                // Keep the native action stable; refresh once it closes.
                if cell.configurationState.isSwiped {
                    deferredSwipeRefresh = true
                } else {
                    configure(cell, item: item)
                }
            }
        }
    }

    private func configure(_ cell: UICollectionViewListCell, item: Item) {
        // The shared SwiftUI row already draws the tree and its indentation.
        cell.indentationLevel = 0
        cell.indentationWidth = 0
        cell.backgroundConfiguration = .clear()
        switch item {
        case let .heading(category):
            cell.isAccessibilityElement = false
            cell.accessibilityIdentifier = nil
            cell.contentConfiguration = UIHostingConfiguration {
                configuration.heading(category, category != configuration.tree.sections.first?.category)
            }.margins(.all, 0)
            cell.accessories = []
        case let .wallet(id):
            guard let entry = entries[id] else { return }
            cell.isAccessibilityElement = false
            cell.accessibilityIdentifier = "settings.wallet.\(id)"
            cell.contentConfiguration = UIHostingConfiguration {
                configuration.row(entry)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { [weak self] in self?.select(id) }
            }.margins(.all, 0)
            cell.accessories = [
                .delete { [weak self] in
                    guard let self, self.configuration.enabled else { return }
                    self.configuration.onDelete(id)
                }
            ]
        case .actions:
            cell.isAccessibilityElement = false
            cell.accessibilityIdentifier = nil
            cell.contentConfiguration = UIHostingConfiguration { configuration.footer }.margins(.all, 0)
            cell.accessories = []
        }
    }

    override func collectionView(_ collectionView: UICollectionView, shouldSelectItemAt indexPath: IndexPath) -> Bool {
        guard case .wallet = dataSource.itemIdentifier(for: indexPath) else { return false }
        return configuration.enabled && (!configuration.editing || configuration.allowsSelectionWhileEditing)
    }

    override func collectionView(_ collectionView: UICollectionView, shouldHighlightItemAt indexPath: IndexPath) -> Bool {
        guard case .heading = dataSource.itemIdentifier(for: indexPath) else { return true }
        return false
    }

    override func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        collectionView.deselectItem(at: indexPath, animated: true)
        guard case let .wallet(id) = dataSource.itemIdentifier(for: indexPath) else { return }
        select(id)
    }

    private func select(_ id: String) {
        guard configuration.enabled, !configuration.editing || configuration.allowsSelectionWhileEditing else { return }
        configuration.onSelect(id)
    }

    override func collectionView(_ collectionView: UICollectionView,
        contextMenuConfigurationForItemAt indexPath: IndexPath, point: CGPoint) -> UIContextMenuConfiguration? {
        guard configuration.enabled,
              let cell = collectionView.cellForItem(at: indexPath) as? UICollectionViewListCell,
              !cell.configurationState.isSwiped,
              case let .wallet(id) = dataSource.itemIdentifier(for: indexPath),
              let menu = configuration.contextMenu(id) else { return nil }
        // Let the list own both gestures. A SwiftUI context menu hosted inside
        // the moving row must not compete with UIKit's exposed swipe buttons.
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

private final class WalletFamilyCell: UICollectionViewListCell {
    var onSwipeEnded: (() -> Void)?
    private var wasSwiped = false

    override func updateConfiguration(using state: UICellConfigurationState) {
        super.updateConfiguration(using: state)
        let ended = wasSwiped && !state.isSwiped
        wasSwiped = state.isSwiped
        if ended {
            // Leave UIKit's configuration callback before refreshing the row.
            DispatchQueue.main.async { [weak self] in self?.onSwipeEnded?() }
        }
    }
}
