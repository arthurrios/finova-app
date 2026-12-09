//
//  ImportFlowDelegate.swift
//  Finova
//

import Foundation

protocol ImportFlowDelegate: AnyObject {
    /// The file parsed cleanly enough to review directly.
    func navigateToImportReview(file: LoadedFile, plan: ImportPlan)
    /// Inference was unsure about something structural; let the user correct it first.
    func navigateToImportMapping(file: LoadedFile, plan: ImportPlan)
    /// The user corrected the mapping and wants to see the diff again.
    func didConfirmImportMapping(file: LoadedFile, plan: ImportPlan)
    /// "Create card" on a fatura review. The review stays below and reads the cards again when
    /// the user comes back (plan §6.1).
    func navigateToAddCreditCardFromImport()
    func didFinishImport()
    func dismissImport()
}
