//
//  LWTipPurchaseState.swift
//  TipStore
//

import Foundation

@objc public enum LWTipPurchaseState: Int {
    case success = 0
    case cancelled = 1
    case pending = 2
    case failed = 3
}
