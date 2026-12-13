//
//  LWTipProduct.swift
//  TipStore
//
//  Obj-C visible snapshot of a StoreKit 2 product.
//

import Foundation
import StoreKit

@objcMembers
public final class LWTipProduct: NSObject {
    public let identifier: String
    public let displayName: String
    public let displayPrice: String

    // Keep the StoreKit type out of the generated Obj-C header.
    init(_ product: Product) {
        self.identifier = product.id
        self.displayName = product.displayName
        self.displayPrice = product.displayPrice
    }
}
