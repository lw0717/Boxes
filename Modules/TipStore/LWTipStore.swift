//
//  LWTipStore.swift
//  TipStore
//
//  StoreKit 2 wrapper exposed to the Objective-C app.
//

import Foundation
import StoreKit

private enum LWTipLoadError: Error, LocalizedError {
    case timeout

    var errorDescription: String? { "商品加载超时" }
}

@objcMembers
public final class LWTipStore: NSObject {
    public static let shared = LWTipStore()

    private static let productIDs = [
        "com.lw.NC1020.tip.coffee",
        "com.lw.NC1020.tip.lunch",
        "com.lw.NC1020.tip.token",
    ]
    private var productsByID: [String: Product] = [:]
    private var listener: Task<Void, Never>?

    private override init() {
        super.init()
        listener = Task.detached(priority: .background) {
            for await result in Transaction.updates {
                switch result {
                case .verified(let transaction):
                    guard Self.productIDs.contains(transaction.productID) else { continue }
                    // Consumables have nothing to deliver; finish immediately.
                    await transaction.finish()
                case .unverified(let transaction, _):
                    guard Self.productIDs.contains(transaction.productID) else { continue }
                    // Finish unverified transactions too, otherwise they are
                    // redelivered on every launch and never leave the queue.
                    await transaction.finish()
                }
            }
        }
    }

    deinit {
        listener?.cancel()
    }

    public func canMakePayments() -> Bool {
        AppStore.canMakePayments
    }

    public func loadProducts(_ completion: @escaping ([LWTipProduct]?, Error?) -> Void) {
        #if DEBUG
        NSLog("[TipStore] loadProducts start ids=%@", Self.productIDs.description)
        #endif
        Task {
            // Race the StoreKit request against a 10s timeout so the UI never
            // sits on "正在加载商品…" forever (e.g. sandbox/network hiccup).
            let result = await withTaskGroup(of: Result<[Product], Error>.self) { group in
                group.addTask {
                    do {
                        return .success(try await Product.products(for: Self.productIDs))
                    } catch {
                        return .failure(error)
                    }
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 10_000_000_000)
                    return .failure(LWTipLoadError.timeout)
                }
                defer { group.cancelAll() }
                return await group.next() ?? .failure(LWTipLoadError.timeout)
            }

            switch result {
            case .success(let fetched):
                #if DEBUG
                NSLog("[TipStore] fetched count=%ld ids=%@", fetched.count, fetched.map(\.id).description)
                #endif
                // Preserve the order declared in productIDs.
                let ordered = Self.productIDs.compactMap { id in
                    fetched.first { $0.id == id }
                }
                let snapshots = ordered.map { LWTipProduct($0) }
                await MainActor.run {
                    productsByID = Dictionary(uniqueKeysWithValues: ordered.map { ($0.id, $0) })
                    completion(snapshots, nil)
                }
            case .failure(let error):
                #if DEBUG
                NSLog("[TipStore] loadProducts error=%@", String(describing: error))
                #endif
                await MainActor.run { completion(nil, error) }
            }
        }
    }

    public func purchase(_ productID: String,
                         completion: @escaping (LWTipPurchaseState, Error?) -> Void) {
        Task { @MainActor in
            guard let product = productsByID[productID] else {
                completion(.failed, nil)
                return
            }
            do {
                switch try await product.purchase() {
                case .success(let verification):
                    switch verification {
                    case .verified(let transaction):
                        await transaction.finish()
                        completion(.success, nil)
                    case .unverified(let transaction, let error):
                        await transaction.finish()
                        completion(.failed, error)
                    }
                case .userCancelled:
                    completion(.cancelled, nil)
                case .pending:
                    completion(.pending, nil)
                @unknown default:
                    completion(.failed, nil)
                }
            } catch {
                completion(.failed, error)
            }
        }
    }
}
