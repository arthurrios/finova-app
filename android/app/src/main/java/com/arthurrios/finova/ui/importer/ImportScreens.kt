package com.arthurrios.finova.ui.importer

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import androidx.activity.compose.BackHandler
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.CreditCard
import androidx.compose.material.icons.outlined.Edit
import androidx.compose.material.icons.automirrored.outlined.Label
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material.icons.outlined.AccountBalance
import androidx.compose.material.icons.outlined.CreditCard
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material.icons.outlined.ErrorOutline
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.AssistChip
import androidx.compose.material3.AssistChipDefaults
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.pluralStringResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.purchases.PaidFeature
import com.arthurrios.finova.domain.importer.ColumnRole
import com.arthurrios.finova.domain.importer.CsvImportEngine
import com.arthurrios.finova.domain.importer.DateFormatSpec
import com.arthurrios.finova.domain.importer.DetectedFileFormat
import com.arthurrios.finova.domain.importer.PdfOnlyGate
import com.arthurrios.finova.domain.importer.Disposition
import com.arthurrios.finova.domain.importer.ImportBatch
import com.arthurrios.finova.domain.importer.ImportBatchStatus
import com.arthurrios.finova.domain.importer.ImportError
import com.arthurrios.finova.domain.importer.ImportRow
import com.arthurrios.finova.domain.importer.NumberFormatPreview
import com.arthurrios.finova.domain.importer.NumberFormatSpec
import com.arthurrios.finova.domain.importer.RowDecision
import com.arthurrios.finova.domain.importer.RowError
import com.arthurrios.finova.domain.importer.RowWarning
import com.arthurrios.finova.domain.importer.SignConvention
import com.arthurrios.finova.domain.importer.pdf.ReconciliationResult
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.ui.components.FinovaAccentOutlinedButton
import com.arthurrios.finova.ui.components.FinovaButton
import com.arthurrios.finova.ui.components.ScreenHeader
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.format.Money
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.DateFormat
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Date

private val CardShape = RoundedCornerShape(CornerRadius.ExtraLarge)
// Display only, in the user's own order (en_US 12/20/2026, pt_BR 20/12/2026).
private val DayMonthYear: DateTimeFormatter get() = com.arthurrios.finova.ui.format.LocaleDates.numericDate()

/**
 * What the picker offers. 2.0 imports PDF statements only (Arthur, 2026-12-10): CSV and Excel were
 * never tested against real bank exports. [readFile] also checks the CONTENT, so a file that is not
 * really a PDF ends as [ImportError.PdfOnly]. The CSV/Excel engine stays for a later release.
 */
private val PickerTypes = arrayOf("application/pdf")

// ---- History ---------------------------------------------------------------------------------------

/**
 * The way into the feature: pick a file, or undo a past import. Port of ImportHistoryViewController.
 */
@Composable
fun ImportHistoryScreen(viewModel: ImportViewModel, onBack: () -> Unit, onStep: (ImportStep) -> Unit) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    val history by viewModel.history.collectAsStateWithLifecycle()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var message by remember { mutableStateOf<ImportMessage?>(null) }
    var selected by remember { mutableStateOf<ImportBatch?>(null) }
    var confirmUndo by remember { mutableStateOf<Pair<ImportBatch, Int>?>(null) }

    LaunchedEffect(viewModel) { viewModel.steps.collect(onStep) }
    LaunchedEffect(viewModel) { viewModel.messages.collect { message = it } }

    // Several files at once: some banks give one month per file. Each file gets its own review.
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenMultipleDocuments()) { uris ->
        if (uris.isEmpty()) return@rememberLauncherForActivityResult // backed out of the picker: not an error
        scope.launch {
            val picked = withContext(Dispatchers.IO) {
                uris.map { uri ->
                    when (val loaded = readFile(context, uri)) {
                        is Result.Success -> ImportViewModel.PickedFile.Ready(loaded.file)
                        is Result.Failure -> ImportViewModel.PickedFile.Unreadable(loaded.error)
                    }
                }
            }
            viewModel.enqueue(picked)
        }
    }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.import_history_title), subtitle = null, onBack = onBack)
        Box(Modifier.weight(1f).fillMaxWidth()) {
            if (history.isEmpty()) {
                Text(
                    stringResource(R.string.import_history_empty), style = FinovaType.TextSM, color = FinovaColors.Gray500,
                    textAlign = TextAlign.Center, modifier = Modifier.align(Alignment.Center).padding(horizontal = Spacing.S6),
                )
            } else {
                LazyColumn(
                    verticalArrangement = Arrangement.spacedBy(Spacing.S2),
                    modifier = Modifier.fillMaxSize().padding(horizontal = Spacing.S4),
                    contentPadding = androidx.compose.foundation.layout.PaddingValues(vertical = Spacing.S4),
                ) {
                    items(history, key = { it.uuid }) { batch -> BatchRow(batch, state.currencyCode) { selected = batch } }
                }
            }
            if (state.parsing) {
                androidx.compose.material3.CircularProgressIndicator(color = FinovaColors.MainMagenta, modifier = Modifier.align(Alignment.Center))
            }
        }
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S2),
            modifier = Modifier.navigationBarsPadding().padding(start = Spacing.S4, end = Spacing.S4, bottom = Spacing.S3),
        ) {
            FinovaButton(
                text = stringResource(R.string.import_history_pick_file),
                onClick = {
                    // Subscriptions (2.0): Free has a few PDF imports a month; Plus has no limit.
                    val entitlements = context.appContainer.entitlements
                    if (entitlements.requirePlus(PaidFeature.PDF_IMPORT, entitlements.canStartPdfImport())) picker.launch(PickerTypes)
                },
                loading = state.parsing,
                modifier = Modifier.fillMaxWidth(),
            )
            Text(
                stringResource(R.string.import_history_footnote), style = FinovaType.TextXS, color = FinovaColors.Gray500,
                textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth(),
            )
        }
    }

    selected?.let { batch -> BatchDetailsSheet(batch, viewModel, onDismiss = { selected = null }) { live -> selected = null; confirmUndo = batch to live } }
    confirmUndo?.let { (batch, live) ->
        AlertDialog(
            onDismissRequest = { confirmUndo = null },
            title = { Text(stringResource(R.string.import_history_undo_confirm_title)) },
            text = {
                // As iOS: the file's rows, then the extra installments the import created for an
                // "n/m" row, counted apart. `live` is the visible rows (no hidden series parent).
                val rows = minOf(batch.rowsAddedFromFile, live)
                val extra = live - rows
                Text(
                    listOfNotNull(
                        pluralStringResource(R.plurals.import_history_undo_confirm_message, rows, rows, batch.sourceFilename),
                        if (extra > 0) pluralStringResource(R.plurals.import_history_undo_confirm_installments, extra, extra) else null,
                        stringResource(R.string.import_history_undo_confirm_kept_edited),
                    ).joinToString(" "),
                )
            },
            confirmButton = {
                TextButton(onClick = { confirmUndo = null; viewModel.rollback(batch) }) {
                    Text(stringResource(R.string.import_history_undo), color = FinovaColors.MainRed)
                }
            },
            dismissButton = { TextButton(onClick = { confirmUndo = null }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    message?.let { current ->
        if (current is ImportMessage.PdfPassword) {
            PdfPasswordDialog(current.wrong, onCancel = { message = null; viewModel.startNextFile() }) { password ->
                message = null
                viewModel.parse(current.file, password)
            }
        } else {
            MessageDialog(current) { message = null; viewModel.startNextFile() }
        }
    }
}

@Composable
private fun BatchRow(batch: ImportBatch, currencyCode: String, onClick: () -> Unit) {
    val spent = batch.status == ImportBatchStatus.RolledBack
    Column(
        verticalArrangement = Arrangement.spacedBy(2.dp),
        modifier = Modifier
            .fillMaxWidth()
            .clip(CardShape)
            .background(FinovaColors.Gray100)
            .border(1.dp, FinovaColors.Gray300, CardShape)
            .clickable(onClick = onClick)
            .padding(horizontal = Spacing.S4, vertical = Spacing.S3)
            .alpha(if (spent) 0.55f else 1f),
    ) {
        Text(batch.sourceFilename, style = FinovaType.TitleSM, color = FinovaColors.Gray700, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
        Text(summary(batch, currencyCode), style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 2)
        Text(
            listOfNotNull(dateTime(batch.createdAt), range(batch)).joinToString(" · "),
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
    }
}

@Composable
private fun summary(batch: ImportBatch, currencyCode: String): String = when (batch.status) {
    ImportBatchStatus.RolledBack -> stringResource(R.string.import_history_status_rolled_back, batch.rolledBackAt?.let(::dateTime).orEmpty())
    ImportBatchStatus.Applied -> stringResource(R.string.import_history_status_applied, batch.rowsAddedFromFile, Money.format(kotlin.math.abs(batch.amountTotal), currencyCode))
    ImportBatchStatus.Failed -> stringResource(R.string.import_history_status_failed)
    else -> stringResource(R.string.import_history_status_interrupted)
}

private fun dateTime(millis: Long): String =
    DateTimeFormatter.ofLocalizedDateTime(FormatStyle.MEDIUM, FormatStyle.SHORT)
        .format(Instant.ofEpochMilli(millis).atZone(ZoneId.systemDefault()))

private fun range(batch: ImportBatch): String? {
    val min = batch.dateMin ?: return null
    val max = batch.dateMax ?: return null
    return "${min.format(DayMonthYear)} – ${max.format(DayMonthYear)}"
}

/** What iOS shows in an action sheet: the counts, the notes, and Undo. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun BatchDetailsSheet(batch: ImportBatch, viewModel: ImportViewModel, onDismiss: () -> Unit, onUndo: (live: Int) -> Unit) {
    var live by remember(batch.uuid) { mutableStateOf<Int?>(null) }
    LaunchedEffect(batch.uuid) { live = viewModel.liveCount(batch) }
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = FinovaColors.SheetSurface) {
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S3),
            modifier = Modifier.navigationBarsPadding().padding(start = Spacing.S5, end = Spacing.S5, bottom = Spacing.S5),
        ) {
            Text(batch.sourceFilename, style = FinovaType.TitleMD, color = FinovaColors.Gray700)
            Text(stringResource(R.string.import_history_detail_rows, batch.rowsInserted, live ?: 0), style = FinovaType.TextSM, color = FinovaColors.Gray600)
            Text(stringResource(R.string.import_history_detail_skipped, batch.rowsSkipped, batch.rowsFailed), style = FinovaType.TextSM, color = FinovaColors.Gray600)
            batch.notes?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.Gray500) }
            if (batch.status.isRollbackable) {
                Spacer(Modifier.height(Spacing.S2))
                FinovaAccentOutlinedButton(
                    text = stringResource(R.string.import_history_undo),
                    onClick = { onUndo(live ?: 0) },
                    modifier = Modifier.fillMaxWidth(),
                )
            }
        }
    }
}

private sealed interface Result {
    class Success(val file: LoadedFile) : Result
    class Failure(val error: ImportError) : Result
}

/** Reads the picked file whole, refusing an empty or oversized one before it is loaded. */
private fun readFile(context: Context, uri: Uri): Result = try {
    var name = uri.lastPathSegment ?: "statement"
    var size = -1L
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { cursor ->
        if (cursor.moveToFirst()) {
            cursor.getString(0)?.let { name = it }
            if (!cursor.isNull(1)) size = cursor.getLong(1)
        }
    }
    when {
        size > CsvImportEngine.MAX_FILE_BYTES -> Result.Failure(ImportError.FileTooLarge(size.toInt(), CsvImportEngine.MAX_FILE_BYTES))
        else -> {
            val bytes = context.contentResolver.openInputStream(uri)?.use { it.readBytes() } ?: ByteArray(0)
            when {
                bytes.isEmpty() -> Result.Failure(ImportError.EmptyFile)
                bytes.size > CsvImportEngine.MAX_FILE_BYTES -> Result.Failure(ImportError.FileTooLarge(bytes.size, CsvImportEngine.MAX_FILE_BYTES))
                PdfOnlyGate.check(bytes) != null -> Result.Failure(ImportError.PdfOnly)
                else -> Result.Success(LoadedFile(name, bytes))
            }
        }
    }
} catch (e: Exception) {
    Result.Failure(ImportError.CannotReadFile)
}

/**
 * Asks for a locked PDF's password. The text lives in this dialog only (plain `remember`, so not in
 * saved state) and goes straight to [onOpen]; nothing keeps it.
 */
@Composable
private fun PdfPasswordDialog(wrong: Boolean, onCancel: () -> Unit, onOpen: (String) -> Unit) {
    var password by remember { mutableStateOf("") }
    AlertDialog(
        onDismissRequest = onCancel,
        title = { Text(stringResource(R.string.import_pdf_password_title)) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(Spacing.S2)) {
                Text(stringResource(if (wrong) R.string.import_error_pdf_password_wrong else R.string.import_error_pdf_password_required))
                OutlinedTextField(
                    value = password,
                    onValueChange = { password = it },
                    singleLine = true,
                    label = { Text(stringResource(R.string.import_pdf_password_field)) },
                    visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                    keyboardOptions = androidx.compose.foundation.text.KeyboardOptions(keyboardType = androidx.compose.ui.text.input.KeyboardType.Password),
                )
            }
        },
        confirmButton = { TextButton(onClick = { onOpen(password) }, enabled = password.isNotEmpty()) { Text(stringResource(R.string.import_pdf_password_open)) } },
        dismissButton = { TextButton(onClick = onCancel) { Text(stringResource(R.string.alert_cancel)) } },
    )
}

@Composable
private fun MessageDialog(message: ImportMessage, onDismiss: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(stringResource(R.string.import_error_title)) },
        text = { Text(messageText(message)) },
        confirmButton = { TextButton(onClick = onDismiss) { Text(stringResource(R.string.alert_ok)) } },
    )
}

@Composable
private fun messageText(message: ImportMessage): String = when (message) {
    is ImportMessage.Failure -> errorText(message.error)
    is ImportMessage.BatchTooLarge -> stringResource(R.string.import_error_batch_too_large, message.count, message.limit)
    ImportMessage.ApplyFailed -> stringResource(R.string.import_error_apply_failed)
    ImportMessage.MappingIncomplete -> stringResource(R.string.import_mapping_error_incomplete)
    ImportMessage.SignUnsupported -> stringResource(R.string.import_mapping_error_sign_unsupported)
    is ImportMessage.KeptEdited -> pluralStringResource(R.plurals.import_history_undo_kept_edited, message.count, message.count)
    is ImportMessage.UndoBlocked -> stringResource(R.string.import_history_undo_blocked, message.filename)
    is ImportMessage.PdfPassword -> stringResource(R.string.import_error_pdf_password_required)
}

/** Concrete about numbers and formats: "too large" without the figure leaves nothing to act on. */
@Composable
private fun errorText(error: ImportError): String = when (error) {
    ImportError.CannotReadFile -> stringResource(R.string.import_error_cannot_read)
    is ImportError.FileTooLarge -> stringResource(R.string.import_error_too_large, error.bytes / 1_048_576, error.limit / 1_048_576)
    is ImportError.TooManyRows -> stringResource(R.string.import_error_too_many_rows, error.count, error.limit)
    ImportError.EmptyFile -> stringResource(R.string.import_error_empty)
    ImportError.NotTextual -> stringResource(R.string.import_error_not_textual)
    is ImportError.UnterminatedQuote -> stringResource(R.string.import_error_unterminated_quote, error.line)
    ImportError.NoUsableColumns -> stringResource(R.string.import_error_no_usable_columns)
    is ImportError.WrongFileFormat -> stringResource(R.string.import_error_wrong_format, formatName(error))
    is ImportError.NotTabular -> stringResource(R.string.import_error_not_tabular, error.details)
    ImportError.InconsistentDateFormat -> stringResource(R.string.import_error_inconsistent_dates)
    ImportError.Cancelled -> stringResource(R.string.import_error_cannot_read)
    ImportError.PdfPasswordRequired -> stringResource(R.string.import_error_pdf_password_required)
    ImportError.PdfPasswordWrong -> stringResource(R.string.import_error_pdf_password_wrong)
    ImportError.PdfNoTransactions -> stringResource(R.string.import_error_pdf_no_transactions)
    ImportError.PdfOnly -> stringResource(R.string.import_error_pdf_only)
}

@Composable
private fun formatName(error: ImportError.WrongFileFormat): String = stringResource(
    when {
        error.encrypted -> R.string.import_format_encrypted
        error.detected == DetectedFileFormat.ZipContainer -> R.string.import_format_spreadsheet
        error.detected == DetectedFileFormat.Ole2Document -> R.string.import_format_excel_legacy
        error.detected == DetectedFileFormat.Pdf -> R.string.import_format_pdf
        error.detected == DetectedFileFormat.Rtf -> R.string.import_format_rtf
        else -> R.string.import_format_binary
    },
)

// ---- Mapping ---------------------------------------------------------------------------------------

private enum class MappingField(val title: Int, val role: ColumnRole? = null, val optional: Boolean = false) {
    DateFormat(R.string.import_mapping_field_date_format),
    NumberFormat(R.string.import_mapping_field_number_format),
    Sign(R.string.import_mapping_field_sign),
    DateColumn(R.string.import_mapping_field_date_column, ColumnRole.Date),
    DescriptionColumn(R.string.import_mapping_field_description_column, ColumnRole.Description, optional = true),
    AmountColumn(R.string.import_mapping_field_amount_column, ColumnRole.Amount, optional = true),
    DebitColumn(R.string.import_mapping_field_debit_column, ColumnRole.Debit, optional = true),
    CreditColumn(R.string.import_mapping_field_credit_column, ColumnRole.Credit, optional = true),
    FlagColumn(R.string.import_mapping_field_flag_column, ColumnRole.DirectionFlag, optional = true),
}

/**
 * A confirmation screen, not a form: every field arrives with the engine's best guess, and the ones it
 * was least sure of are in red. Port of ImportMappingViewController.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun ImportMappingScreen(viewModel: ImportViewModel, onBack: () -> Unit, onStep: (ImportStep) -> Unit) {
    val state by viewModel.state.collectAsStateWithLifecycle()
    var message by remember { mutableStateOf<ImportMessage?>(null) }
    var picking by remember { mutableStateOf<MappingField?>(null) }
    LaunchedEffect(viewModel) { viewModel.steps.collect(onStep) }
    LaunchedEffect(viewModel) { viewModel.messages.collect { message = it } }

    val plan = state.plan
    val schema = state.schema
    if (plan == null || schema == null) {
        if (state.hasNothingToShow) LaunchedEffect(Unit) { onBack() }
        return
    }
    val confidence = plan.confidence
    val weak = buildSet {
        if (confidence.dateFormat.score < 0.6) add(MappingField.DateFormat)
        if (confidence.numberFormat.score < 0.9) add(MappingField.NumberFormat)
        if (confidence.signConvention.score < 0.6) add(MappingField.Sign)
        if (confidence.columnRoles.score < 0.6) addAll(listOf(MappingField.DateColumn, MappingField.DescriptionColumn, MappingField.AmountColumn))
        if (schema.signConvention !in schema.supportedSignConventions) add(MappingField.Sign)
    }
    val columnCount = plan.rows.firstOrNull()?.rawCells?.size ?: schema.roles.size
    fun preview(format: NumberFormatSpec): String =
        NumberFormatPreview.amounts(plan.rows.map { it.rawCells }, schema, format)
            .joinToString("  ") { (if (it < 0) "-" else "") + Money.format(kotlin.math.abs(it), state.currencyCode) }
            .ifEmpty { "—" }
    fun sample(index: Int, limit: Int = 3) = plan.rows.take(limit).mapNotNull { it.rawCells.getOrNull(index) }.filter { it.isNotEmpty() }.joinToString(" · ")
    @Composable
    fun columnLabel(index: Int?): String = when {
        index == null -> stringResource(R.string.import_mapping_column_none)
        sample(index, 1).isEmpty() -> stringResource(R.string.import_mapping_column_number, index + 1)
        else -> "${index + 1}: ${sample(index, 1)}"
    }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(title = stringResource(R.string.import_mapping_title), subtitle = state.file?.displayName, onBack = onBack)
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S2),
            modifier = Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(Spacing.S4),
        ) {
            Text(stringResource(R.string.import_mapping_header).uppercase(), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(start = Spacing.S2))
            Column(Modifier.clip(CardShape).background(FinovaColors.Gray100)) {
                MappingField.entries.forEachIndexed { index, field ->
                    if (index > 0) HorizontalDivider(color = FinovaColors.Gray300, modifier = Modifier.padding(start = Spacing.S4))
                    val value = when (field) {
                        MappingField.DateFormat -> schema.dateFormat.pattern
                        MappingField.NumberFormat -> numberFormatLabel(schema.numberFormat) + "  ·  " + preview(schema.numberFormat)
                        MappingField.Sign -> stringResource(signLabel(schema.signConvention))
                        else -> columnLabel(schema.column(field.role!!))
                    }
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier.fillMaxWidth().heightIn(min = 52.dp).clickable { picking = field }.padding(horizontal = Spacing.S4, vertical = Spacing.S2),
                    ) {
                        Text(
                            stringResource(field.title), style = FinovaType.TextSM,
                            color = if (field in weak) FinovaColors.MainRed else FinovaColors.Gray700,
                        )
                        Spacer(Modifier.width(Spacing.S3))
                        Text(
                            value, style = FinovaType.TextSM, color = FinovaColors.Gray500, textAlign = TextAlign.End,
                            maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f),
                        )
                        Spacer(Modifier.width(Spacing.S2))
                        Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
                    }
                }
            }
            Text(stringResource(R.string.import_mapping_footer), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S2))
        }
        FinovaButton(
            text = stringResource(R.string.import_mapping_confirm),
            onClick = viewModel::confirmMapping,
            loading = state.parsing,
            modifier = Modifier.fillMaxWidth().navigationBarsPadding().padding(Spacing.S4),
        )
    }

    picking?.let { field ->
        val options: List<Pair<String, () -> Unit>> = when (field) {
            MappingField.DateFormat -> DateFormatSpec.Candidates.map { spec -> spec.pattern to { viewModel.setDateFormat(spec) } }
            // Each choice shows what this file's first amounts become under it.
            MappingField.NumberFormat -> listOf(NumberFormatSpec.PtBR, NumberFormatSpec.EnUS).map { format ->
                "${numberFormatLabel(format)}  →  ${preview(format)}" to { viewModel.setNumberFormat(format) }
            }
            // Only the options the mapped columns can carry.
            MappingField.Sign -> schema.supportedSignConventions.map { convention -> stringResource(signLabel(convention)) to { viewModel.setSignConvention(convention) } }
            else -> {
                val role = field.role!!
                val none = if (field.optional) listOf(stringResource(R.string.import_mapping_column_none) to { viewModel.clearRole(role) }) else emptyList()
                none + (0 until columnCount).map { index ->
                    val sample = sample(index)
                    (if (sample.isEmpty()) stringResource(R.string.import_mapping_column_number, index + 1) else "${index + 1}: $sample") to { viewModel.setColumn(index, role) }
                }
            }
        }
        val title = if (field.role == null) stringResource(field.title) else stringResource(R.string.import_mapping_column_pick)
        OptionSheet(title, options) { picking = null }
    }
    message?.let { current ->
        if (current is ImportMessage.PdfPassword) {
            PdfPasswordDialog(current.wrong, onCancel = { message = null }) { password ->
                message = null
                viewModel.parse(current.file, password)
            }
        } else {
            MessageDialog(current) { message = null }
        }
    }
}

/** The format by an example, which reads the same in any language. */
private fun numberFormatLabel(format: NumberFormatSpec) = if (format.decimalSeparator == ',') "1.234,56" else "1,234.56"

private fun signLabel(convention: SignConvention) = when (convention) {
    SignConvention.NegativeIsExpense -> R.string.import_mapping_sign_negative_is_expense
    SignConvention.PositiveIsExpense -> R.string.import_mapping_sign_positive_is_expense
    SignConvention.SeparateDebitCredit -> R.string.import_mapping_sign_separate_columns
    SignConvention.IndicatorColumn -> R.string.import_mapping_sign_indicator_column
}

/** iOS picks from an action sheet; Android from a bottom sheet list. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun OptionSheet(title: String, options: List<Pair<String, () -> Unit>>, selected: String? = null, onDismiss: () -> Unit) {
    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = FinovaColors.SheetSurface) {
        Text(title, style = FinovaType.TitleMD, color = FinovaColors.Gray700, modifier = Modifier.padding(start = Spacing.S5, end = Spacing.S5, bottom = Spacing.S2))
        LazyColumn(Modifier.heightIn(max = 520.dp).navigationBarsPadding()) {
            items(options) { (label, action) ->
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.fillMaxWidth().clickable { action(); onDismiss() }.padding(horizontal = Spacing.S5, vertical = Spacing.S4),
                ) {
                    Text(label, style = FinovaType.TextSM, color = FinovaColors.Gray700, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    if (label == selected) Icon(Icons.Filled.CheckCircle, null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(18.dp))
                }
            }
        }
    }
}

// ---- Review ----------------------------------------------------------------------------------------

/**
 * The diff the user signs off on, then the apply. Port of ImportReviewViewController: a step bar at
 * the top, then (bank and card, for a PDF) → transactions → cards → final review. Nothing is written
 * until "Add transactions" on the last step.
 */
@Composable
fun ImportReviewScreen(viewModel: ImportViewModel, onDiscard: () -> Unit, onFinished: () -> Unit, onCreateCard: () -> Unit = {}) {
    val reviewContext = LocalContext.current
    val state by viewModel.state.collectAsStateWithLifecycle()
    var pickCard by remember { mutableStateOf(false) }
    var pickBank by remember { mutableStateOf(false) }
    // Back from "Create card": the new card may match the printed digits, or is the one to fill next.
    androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
        viewModel.refreshCards()
        onPauseOrDispose { }
    }
    var confirmApply by remember { mutableStateOf(false) }
    var confirmDiscard by remember { mutableStateOf(false) }
    var editing by remember { mutableStateOf<ImportRow?>(null) }
    var signFor by remember { mutableStateOf<ImportRow?>(null) }
    var categoryFor by remember { mutableStateOf<ImportRow?>(null) }

    // Nothing is written yet, but laying out the diff is work. Back goes one step back; from the
    // first step, leaving asks first.
    BackHandler(enabled = state.applying == null && state.plan != null) { if (!viewModel.goBack()) confirmDiscard = true }
    val plan = state.plan
    if (plan == null) {
        // Restored after the process died: the plan lived in memory only. Back to history, not a blank dead end.
        if (state.hasNothingToShow) LaunchedEffect(Unit) { onDiscard() }
        return
    }
    val resolved = state.resolved
    val code = state.currencyCode
    val step = state.step
    val listState = androidx.compose.foundation.lazy.rememberLazyListState()
    // A new step starts at its top.
    LaunchedEffect(step) { listState.scrollToItem(0) }

    Column(Modifier.fillMaxSize().background(FinovaColors.Gray200)) {
        ScreenHeader(
            title = state.queuePosition?.let { (current, total) -> stringResource(R.string.import_review_title_queue, current, total) }
                ?: stringResource(R.string.import_review_title),
            subtitle = state.file?.displayName, onBack = { if (!viewModel.goBack()) confirmDiscard = true })
        StepBar(state)
        LazyColumn(
            state = listState,
            modifier = Modifier.weight(1f).fillMaxWidth(),
            contentPadding = androidx.compose.foundation.layout.PaddingValues(Spacing.S4),
            verticalArrangement = Arrangement.spacedBy(Spacing.S2),
        ) {
            if (step == ReviewStep.Cards) {
                item(key = "card-chips") {
                    CardChips(state, onPick = viewModel::setActiveCard, onNew = onCreateCard)
                }
            }
            for (group in state.sections) {
                val section = group.kind
                val rows = group.rows
                item(key = "header-${group.key}") {
                    val title = group.cardSection?.label ?: stringResource(section.title)
                    val plain = section == ReviewSection.Card || section == ReviewSection.Bank || section == ReviewSection.Summary
                    Text(
                        (if (plain) title else "$title (${group.count})").uppercase(),
                        style = FinovaType.TextXS, color = FinovaColors.Gray500,
                        modifier = Modifier.padding(start = Spacing.S2, top = Spacing.S2),
                    )
                }
                if (section == ReviewSection.Bank) {
                    item(key = "bank-row") { BankRow(state, onClick = { pickBank = true }) }
                    item(key = "bank-note") { NoteText(bankNote(state)) }
                    continue
                }
                if (section == ReviewSection.Card) {
                    item(key = "card-row") { CardRow(state, onClick = { pickCard = true }) }
                    item(key = "card-note") { cardNote(state)?.let { NoteText(it) } }
                    continue
                }
                if (section == ReviewSection.Summary) {
                    item(key = "summary") { SummaryList(state, onLine = { viewModel.goTo(it.step) }) }
                    continue
                }
                if (section == ReviewSection.NotOnBill) {
                    item(key = "not-on-bill") {
                        Column(Modifier.clip(CardShape).background(FinovaColors.Gray100)) {
                            group.ledgerRows.forEachIndexed { index, row ->
                                if (index > 0) HorizontalDivider(color = FinovaColors.Gray300, modifier = Modifier.padding(start = Spacing.S4))
                                LedgerRow(row, code)
                            }
                        }
                    }
                    item(key = "not-on-bill-footer") { NoteText(stringResource(R.string.import_review_section_not_on_bill_footer)) }
                    continue
                }
                item(key = "rows-${group.key}") {
                    Column(Modifier.clip(CardShape).background(FinovaColors.Gray100)) {
                        rows.forEachIndexed { index, row ->
                            if (index > 0) HorizontalDivider(color = FinovaColors.Gray300, modifier = Modifier.padding(start = 52.dp))
                            val onCards = section.isCardStep
                            ReviewRow(
                                row = row,
                                title = state.title(row),
                                category = state.category(row),
                                type = state.type(row),
                                included = state.isIncluded(row),
                                installment = state.installment(row),
                                undecided = state.isUndecided(row),
                                currencyCode = code,
                                mark = if (onCards) CardMark(state.card(state.cardId(row))?.name) else null,
                                onToggle = { if (onCards) viewModel.toggleCard(row) else viewModel.toggle(row) },
                                onCategory = { categoryFor = row },
                                onTap = {
                                    when {
                                        row.disposition.isFailure -> Unit
                                        // No card yet: the tap opens "New card".
                                        onCards -> if (state.activeCardId == null) onCreateCard() else viewModel.toggleCard(row)
                                        row.disposition is Disposition.NeedsDecision && row.disposition.decision != RowDecision.AmbiguousDate -> signFor = row
                                        // The whole row is the tap target. Rename is in the long-press menu.
                                        else -> viewModel.toggle(row)
                                    }
                                },
                                onRename = if (onCards) null else ({ editing = row }),
                            )
                        }
                    }
                }
                group.mismatch?.let { check ->
                    item(key = "mismatch-${group.key}") {
                        Text(
                            stringResource(R.string.import_review_section_card_mismatch, check.last4, Money.format(check.computedCents, code), Money.format(check.printedCents, code)),
                            style = FinovaType.TextXS, color = FinovaColors.Gray700,
                            modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large))
                                .background(FinovaColors.WarningAmber.copy(alpha = 0.12f)).padding(horizontal = Spacing.S3, vertical = Spacing.S2),
                        )
                    }
                }
                section.footer?.let { footer ->
                    item(key = "footer-${group.key}") {
                        Text(stringResource(footer), style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S2))
                    }
                }
            }
        }
        HorizontalDivider(color = FinovaColors.Gray300)
        Column(
            verticalArrangement = Arrangement.spacedBy(Spacing.S2),
            modifier = Modifier.background(FinovaColors.Gray200).navigationBarsPadding().padding(Spacing.S4),
        ) {
            // Saved, but no screen shows a month outside the carousel. As iOS.
            val tooOld = state.newestIncludedDate?.takeIf {
                com.arthurrios.finova.domain.time.SeriesMonths.carouselIndex(java.time.YearMonth.from(it), java.time.YearMonth.now()) == null
            }
            val warning = state.applyError?.let { messageText(it) } ?: when {
                plan.source.wasLossy -> stringResource(R.string.import_review_warning_damaged_file)
                state.priorImport != null -> stringResource(
                    R.string.import_review_warning_already_imported,
                    DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(state.priorImport!!.createdAt)),
                    state.priorImport!!.rowsAddedFromFile,
                )
                tooOld != null -> stringResource(
                    R.string.import_review_warning_too_old,
                    java.time.format.DateTimeFormatter.ofPattern("MMMM yyyy").format(tooOld),
                )
                else -> null
            }
            // The totals banner and the sign question belong to the rows: shown only where the rows are.
            if (step == ReviewStep.Transactions) plan.reconciliation?.let { ReconcileBanner(it, code) }
            if (step == ReviewStep.Transactions || step == ReviewStep.Final) warning?.let { Text(it, style = FinovaType.TextXS, color = FinovaColors.MainRed) }
            if (step == ReviewStep.Transactions && state.needsSignDecision && state.applying == null) SignPrompt(viewModel::resolveAllSigns)
            Row(verticalAlignment = Alignment.CenterVertically) {
                val applying = state.applying
                val activeCard = state.card(state.activeCardId)
                Text(
                    when {
                        applying != null -> stringResource(R.string.import_review_applying, applying.first, applying.second)
                        step == ReviewStep.Cards && activeCard != null -> stringResource(R.string.import_step_cards_count, state.activeCardCount, activeCard.name)
                        else -> stringResource(R.string.import_review_summary, resolved?.rows?.size ?: 0, resolved?.skippedCount ?: 0, resolved?.failedCount ?: 0)
                    },
                    style = FinovaType.TextSM, color = FinovaColors.Gray600, modifier = Modifier.weight(1f),
                )
                if (applying == null && step != ReviewStep.Cards) {
                    val net = state.netTotal
                    Text(
                        (if (net >= 0) "+" else "-") + Money.format(kotlin.math.abs(net), code),
                        // Green when the import adds money, red when it takes money out, neutral at zero.
                        style = FinovaType.TextSMBold, color = FinovaColors.signedAmount(net),
                    )
                }
            }
            state.applying?.let { (done, total) ->
                LinearProgressIndicator(
                    progress = { if (total == 0) 0f else done.toFloat() / total },
                    color = FinovaColors.MainMagenta, trackColor = FinovaColors.Gray300,
                    modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp)),
                )
            }
            // Last step: apply. Other steps: go on to the next one.
            FinovaButton(
                text = stringResource(if (state.isFinalStep) R.string.import_review_apply else R.string.import_step_next),
                onClick = {
                    // Subscriptions (2.0): a Free user who picked several files gets the free number only.
                    val entitlements = reviewContext.appContainer.entitlements
                    when {
                        !state.isFinalStep -> viewModel.goNext()
                        entitlements.requirePlus(PaidFeature.PDF_IMPORT, entitlements.canStartPdfImport()) -> confirmApply = true
                    }
                },
                enabled = if (state.isFinalStep) state.canApply else state.applying == null,
                loading = state.applying != null,
                modifier = Modifier.fillMaxWidth(),
            )
            // First step: discard. Other steps: go back.
            FinovaAccentOutlinedButton(
                text = stringResource(if (state.isFirstStep) R.string.import_review_cancel else R.string.import_step_back),
                onClick = { if (!viewModel.goBack()) confirmDiscard = true },
                enabled = state.applying == null,
                modifier = Modifier.fillMaxWidth(),
            )
        }
    }

    if (confirmApply) {
        AlertDialog(
            onDismissRequest = { confirmApply = false },
            title = { Text(stringResource(R.string.import_confirm_title)) },
            text = { Text((resolved?.rows?.size ?: 0).let { pluralStringResource(R.plurals.import_confirm_message, it, it) }) },
            confirmButton = { TextButton(onClick = { confirmApply = false; viewModel.apply() }) { Text(stringResource(R.string.import_confirm_ok)) } },
            dismissButton = { TextButton(onClick = { confirmApply = false }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    if (confirmDiscard) {
        AlertDialog(
            onDismissRequest = { confirmDiscard = false },
            title = { Text(stringResource(R.string.import_discard_title)) },
            text = { Text(stringResource(R.string.import_discard_message)) },
            confirmButton = {
                TextButton(onClick = { confirmDiscard = false; onDiscard() }) { Text(stringResource(R.string.import_discard_ok), color = FinovaColors.MainRed) }
            },
            dismissButton = { TextButton(onClick = { confirmDiscard = false }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    // Once rows are written there is nothing to cancel, so a single OK.
    state.finished?.let { batch ->
        AlertDialog(
            onDismissRequest = onFinished,
            title = { Text(stringResource(R.string.import_done_title)) },
            text = { Text(pluralStringResource(R.plurals.import_done_message, batch.rowsAddedFromFile, batch.rowsAddedFromFile)) },
            confirmButton = { TextButton(onClick = onFinished) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
    signFor?.let { row ->
        AlertDialog(
            onDismissRequest = { signFor = null },
            title = { Text(state.title(row)) },
            text = { Text(stringResource(R.string.import_review_sign_prompt)) },
            confirmButton = { TextButton(onClick = { signFor = null; viewModel.setType(row, TransactionType.Income) }) { Text(stringResource(R.string.add_transaction_income)) } },
            dismissButton = { TextButton(onClick = { signFor = null; viewModel.setType(row, TransactionType.Expense) }) { Text(stringResource(R.string.add_transaction_expense)) } },
        )
    }
    editing?.let { row ->
        var text by remember(row.fingerprint) { mutableStateOf(state.title(row)) }
        AlertDialog(
            onDismissRequest = { editing = null },
            title = { Text(stringResource(R.string.import_review_edit_title)) },
            text = { OutlinedTextField(value = text, onValueChange = { text = it }, singleLine = true) },
            confirmButton = { TextButton(onClick = { editing = null; viewModel.setTitle(row, text) }) { Text(stringResource(R.string.alert_ok)) } },
            dismissButton = { TextButton(onClick = { editing = null }) { Text(stringResource(R.string.alert_cancel)) } },
        )
    }
    if (pickCard) {
        val choose = { choice: com.arthurrios.finova.domain.importer.FaturaCardChoice -> viewModel.chooseCard(choice) }
        OptionSheet(
            title = stringResource(R.string.import_review_card_picker_title),
            options = state.cards.map { card ->
                stringResource(R.string.import_review_card_value, card.name, card.lastFourDigits) to { choose(com.arthurrios.finova.domain.importer.FaturaCardChoice.Card(card.id)) }
            } + listOf(
                stringResource(R.string.import_review_card_create) to onCreateCard,
                stringResource(R.string.import_review_card_no_card) to { choose(com.arthurrios.finova.domain.importer.FaturaCardChoice.None) },
            ),
            selected = state.chosenCard?.let { stringResource(R.string.import_review_card_value, it.name, it.lastFourDigits) },
        ) { pickCard = false }
    }
    if (pickBank) {
        OptionSheet(
            title = stringResource(R.string.import_review_bank_picker_title),
            options = com.arthurrios.finova.domain.importer.pdf.StatementBank.all.map { bank -> bank.name to { viewModel.chooseBank(bank.id) } } +
                listOf(stringResource(R.string.import_review_bank_other) to { viewModel.chooseBank(com.arthurrios.finova.domain.importer.pdf.StatementBank.UNKNOWN) }),
            selected = state.bank?.name,
        ) { pickBank = false }
    }
    categoryFor?.let { row ->
        val current = state.category(row)
        val names = TransactionCategory.entries.map { it to it.displayName() }.sortedBy { it.second }
        OptionSheet(
            title = stringResource(R.string.import_review_category_title),
            options = names.map { (category, name) -> name to { viewModel.setCategory(row, category) } },
            selected = names.first { it.first == current }.second,
        ) { categoryFor = null }
    }
}

private val ReviewStep.title
    get() = when (this) {
        ReviewStep.Bank -> R.string.import_step_bank
        ReviewStep.Transactions -> R.string.import_step_transactions
        ReviewStep.Cards -> R.string.import_step_cards
        ReviewStep.Final -> R.string.import_step_final
    }

private val ReviewStep.hint
    get() = when (this) {
        ReviewStep.Bank -> R.string.import_step_bank_hint
        ReviewStep.Transactions -> R.string.import_step_transactions_hint
        ReviewStep.Cards -> R.string.import_step_cards_hint
        ReviewStep.Final -> R.string.import_step_final_hint
    }

/** "Step 2 of 4 · Cards", one short bar per step (magenta up to this one), and what to do here. */
@Composable
private fun StepBar(state: ImportUiState) {
    val total = state.steps.size
    val number = state.stepNumber
    val label = stringResource(R.string.import_step_counter, number, total) + " · " + stringResource(state.step.title)
    Column(
        verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        modifier = Modifier.fillMaxWidth().padding(horizontal = Spacing.S4).padding(top = Spacing.S2)
            .semantics(mergeDescendants = true) { },
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S1), modifier = Modifier.fillMaxWidth()) {
            repeat(total) { index ->
                Box(
                    Modifier.weight(1f).height(4.dp).clip(RoundedCornerShape(2.dp))
                        .background(if (index < number) FinovaColors.MainMagenta else FinovaColors.Gray300),
                )
            }
        }
        Spacer(Modifier.height(Spacing.S1))
        Text(label, style = FinovaType.TextSMBold, color = FinovaColors.Gray700)
        Text(stringResource(state.step.hint), style = FinovaType.TextXS, color = FinovaColors.Gray500)
    }
}

/** One chip per card, then "+ New card". The chip picked is the card a row tap puts rows on. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun CardChips(state: ImportUiState, onPick: (Long) -> Unit, onNew: () -> Unit) {
    Row(
        horizontalArrangement = Arrangement.spacedBy(Spacing.S2),
        modifier = Modifier.fillMaxWidth().horizontalScroll(rememberScrollState()),
    ) {
        for (card in state.cards) {
            val picked = card.id == state.activeCardId
            FilterChip(
                selected = picked,
                onClick = { onPick(card.id) },
                label = { Text(stringResource(R.string.import_review_card_value, card.name, card.lastFourDigits), style = FinovaType.TextSMBold) },
                leadingIcon = {
                    Icon(if (picked) Icons.Filled.Check else Icons.Outlined.CreditCard, contentDescription = null, modifier = Modifier.size(18.dp))
                },
                shape = RoundedCornerShape(50),
                colors = FilterChipDefaults.filterChipColors(
                    containerColor = FinovaColors.Gray100,
                    labelColor = FinovaColors.Gray700,
                    iconColor = FinovaColors.Gray700,
                    selectedContainerColor = FinovaColors.AccentFill,
                    selectedLabelColor = FinovaColors.TextOnColor,
                    selectedLeadingIconColor = FinovaColors.TextOnColor,
                ),
                border = FilterChipDefaults.filterChipBorder(
                    enabled = true, selected = picked, borderColor = FinovaColors.Gray300, selectedBorderWidth = 0.dp,
                ),
                modifier = Modifier.height(40.dp),
            )
        }
        AssistChip(
            onClick = onNew,
            label = { Text(stringResource(R.string.import_step_cards_new), style = FinovaType.TextSMBold) },
            leadingIcon = { Icon(Icons.Filled.Add, contentDescription = null, modifier = Modifier.size(18.dp)) },
            shape = RoundedCornerShape(50),
            colors = AssistChipDefaults.assistChipColors(
                containerColor = FinovaColors.Gray100, labelColor = FinovaColors.AccentText, leadingIconContentColor = FinovaColors.MainMagenta,
            ),
            border = BorderStroke(1.dp, FinovaColors.MainMagenta),
            modifier = Modifier.height(40.dp),
        )
    }
}

/** The final step: where each group of rows goes. A tap goes back to the step that sets it. */
@Composable
private fun SummaryList(state: ImportUiState, onLine: (SummaryLine) -> Unit) {
    val code = state.currencyCode
    Column(Modifier.clip(CardShape).background(FinovaColors.Gray100)) {
        state.summaryLines.forEachIndexed { index, line ->
            if (index > 0) HorizontalDivider(color = FinovaColors.Gray300, modifier = Modifier.padding(start = Spacing.S4))
            val card = state.card(line.cardId)
            val title = when (line.kind) {
                SummaryLine.Kind.Account -> stringResource(R.string.import_summary_account)
                SummaryLine.Kind.Card -> card?.let { stringResource(R.string.import_review_card_value, it.name, it.lastFourDigits) } ?: "—"
                SummaryLine.Kind.BillPaid -> stringResource(R.string.import_summary_bill_paid, card?.name ?: "—")
                SummaryLine.Kind.LeftOut -> stringResource(R.string.import_summary_left_out)
                SummaryLine.Kind.Failed -> stringResource(R.string.import_summary_failed)
            }
            var detail = if (line.kind == SummaryLine.Kind.BillPaid) stringResource(R.string.import_summary_bill_paid_detail)
            else stringResource(R.string.import_summary_rows, line.rows)
            if (line.otherInstallments > 0) detail += " · " + stringResource(R.string.import_summary_installments, line.otherInstallments)
            val amount = line.amount?.let { (if (it >= 0) "+" else "-") + Money.format(kotlin.math.abs(it), code) }
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth().clickable { onLine(line) }.padding(horizontal = Spacing.S4, vertical = Spacing.S3),
            ) {
                Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                    Text(title, style = FinovaType.TitleSM, color = FinovaColors.Gray700)
                    Text(listOfNotNull(detail, amount).joinToString("  "), style = FinovaType.TextXS, color = FinovaColors.Gray500)
                }
                Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = FinovaColors.Gray400)
            }
        }
    }
}

/** The bank row: the bank found in the PDF or picked, or "Bank not found". */
@Composable
private fun BankRow(state: ImportUiState, onClick: () -> Unit) {
    val bank = state.bank
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().clip(CardShape).background(FinovaColors.Gray100).clickable(onClick = onClick).padding(Spacing.S4),
    ) {
        androidx.compose.material3.Icon(
            androidx.compose.material.icons.Icons.Outlined.AccountBalance, contentDescription = null, tint = FinovaColors.Gray500,
        )
        Text(
            bank?.name ?: stringResource(R.string.import_review_bank_unknown), style = FinovaType.TitleSM,
            color = if (bank == null) FinovaColors.MainMagenta else FinovaColors.Gray700, modifier = Modifier.weight(1f),
        )
        androidx.compose.material3.Icon(
            androidx.compose.material.icons.Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = FinovaColors.Gray400,
        )
    }
}

/** The note under the bank row: found in the PDF, picked, or not found. */
@Composable
private fun bankNote(state: ImportUiState): String = stringResource(
    when {
        state.bankChoice != null -> R.string.import_review_bank_chosen_note
        state.bank == null -> R.string.import_review_bank_unknown_note
        else -> R.string.import_review_bank_detected_note
    },
)

/** The card row: "Card name •••• 1234", or "Choose a card" (plan §6.1). */
@Composable
private fun CardRow(state: ImportUiState, onClick: () -> Unit) {
    val card = state.chosenCard
    val text = when {
        card != null -> stringResource(R.string.import_review_card_value, card.name, card.lastFourDigits)
        state.plan?.faturaCard?.choice == com.arthurrios.finova.domain.importer.FaturaCardChoice.None -> stringResource(R.string.import_review_card_none_chosen)
        else -> stringResource(R.string.import_review_card_choose)
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(Spacing.S3),
        modifier = Modifier.fillMaxWidth().clip(CardShape).background(FinovaColors.Gray100).clickable(onClick = onClick).padding(Spacing.S4),
    ) {
        androidx.compose.material3.Icon(
            androidx.compose.material.icons.Icons.Outlined.CreditCard, contentDescription = null, tint = FinovaColors.Gray500,
        )
        Text(text, style = FinovaType.TitleSM, color = if (card == null) FinovaColors.AccentText else FinovaColors.Gray700, modifier = Modifier.weight(1f))
        androidx.compose.material3.Icon(
            androidx.compose.material.icons.Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = FinovaColors.Gray400,
        )
    }
}

/** The note under the card row: no card, or the paid-bill note (plan §6.1, §6.2b). */
@Composable
private fun cardNote(state: ImportUiState): String? {
    if (state.chosenCard == null) return stringResource(R.string.import_review_card_none_note)
    val note = state.paidNote ?: return null
    val code = state.currencyCode
    var text = stringResource(R.string.import_review_card_paid_note, Money.format(note.paidCents, code), Money.format(note.totalAfterCents, code))
    if (note.matchesPaid) text += " " + stringResource(R.string.import_review_card_paid_matches)
    else if (note.stillOpenCents > 0) text += " " + stringResource(R.string.import_review_card_paid_open, Money.format(note.stillOpenCents, code))
    return text
}

@Composable
private fun NoteText(text: String) {
    Text(text, style = FinovaType.TextXS, color = FinovaColors.Gray500, modifier = Modifier.padding(horizontal = Spacing.S2))
}

/** A Finova row the bank bill does not list. Read-only: no checkbox, never deleted. */
@Composable
private fun LedgerRow(row: com.arthurrios.finova.domain.model.Transaction, currencyCode: String) {
    Column(Modifier.fillMaxWidth().padding(horizontal = Spacing.S4, vertical = Spacing.S3)) {
        Text(row.title, style = FinovaType.TitleSM, color = FinovaColors.Gray500)
        Text(
            DateFormat.getDateInstance(DateFormat.SHORT).format(Date.from(row.date.atStartOfDay(java.time.ZoneId.systemDefault()).toInstant())) +
                " · " + (if (row.type == TransactionType.Income) "+" else "-") + Money.format(row.amount, currencyCode),
            style = FinovaType.TextXS, color = FinovaColors.Gray500,
        )
    }
}

private val ReviewSection.title
    get() = when (this) {
        ReviewSection.Bank -> R.string.import_review_bank_section
        ReviewSection.Card -> R.string.import_review_card_section
        ReviewSection.CardSection -> R.string.import_review_section_will_add
        ReviewSection.NotOnBill -> R.string.import_review_section_not_on_bill
        ReviewSection.WillBeAdded -> R.string.import_review_section_will_add
        ReviewSection.NeedsDecision -> R.string.import_review_section_needs_decision
        ReviewSection.StatementPayments -> R.string.import_review_section_statement_payments
        ReviewSection.Duplicates -> R.string.import_review_section_duplicates
        ReviewSection.CouldNotBeRead -> R.string.import_review_section_failed
        ReviewSection.CardAssign -> R.string.import_review_section_card_assign
        ReviewSection.BillPaymentAssign -> R.string.import_review_section_bill_payment_assign
        ReviewSection.Summary -> R.string.import_review_section_summary
    }

private val ReviewSection.footer
    get() = when (this) {
        ReviewSection.WillBeAdded, ReviewSection.Bank, ReviewSection.Card, ReviewSection.CardSection, ReviewSection.NotOnBill,
        ReviewSection.CardAssign, ReviewSection.Summary -> null
        ReviewSection.BillPaymentAssign -> R.string.import_review_section_bill_payment_assign_footer
        ReviewSection.NeedsDecision -> R.string.import_review_section_needs_decision_footer
        ReviewSection.StatementPayments -> R.string.import_review_section_statement_payments_footer
        ReviewSection.Duplicates -> R.string.import_review_section_duplicates_footer
        ReviewSection.CouldNotBeRead -> R.string.import_review_section_failed_footer
    }

/**
 * PDF only (plan §5): green when the rows match the printed total, amber when they do not, grey when
 * the statement prints no total. The user can still import; the difference is never "fixed".
 */
/** The printed figure a check compares with, named for the banner ("closing balance"). */
private val ReconciliationResult.CheckKind.label
    get() = when (this) {
        ReconciliationResult.CheckKind.ClosingBalance -> R.string.import_review_reconcile_check_closing_balance
        ReconciliationResult.CheckKind.TotalDue -> R.string.import_review_reconcile_check_total_due
        ReconciliationResult.CheckKind.TotalOut -> R.string.import_review_reconcile_check_total_out
        ReconciliationResult.CheckKind.TotalIn -> R.string.import_review_reconcile_check_total_in
    }

@Composable
private fun ReconcileBanner(result: ReconciliationResult, currencyCode: String) {
    val shown = result.shown
    val (text, background, color) = when {
        result.status == ReconciliationResult.Status.NoTotal || shown == null ->
            Triple(stringResource(R.string.import_review_reconcile_no_total), FinovaColors.Gray100, FinovaColors.Gray500)
        result.status == ReconciliationResult.Status.Match ->
            Triple(stringResource(R.string.import_review_reconcile_match, stringResource(shown.kind.label), Money.format(shown.printedCents, currencyCode)), FinovaColors.MainGreen.copy(alpha = 0.05f), FinovaColors.MainGreen)
        else -> Triple(
            stringResource(
                if (result.balanceBreaks.isEmpty()) R.string.import_review_reconcile_mismatch_no_marks else R.string.import_review_reconcile_mismatch,
                stringResource(shown.kind.label),
                Money.format(shown.computedCents, currencyCode),
                Money.format(shown.printedCents, currencyCode),
                Money.format(kotlin.math.abs(result.differenceCents), currencyCode),
            ),
            FinovaColors.WarningAmber.copy(alpha = 0.12f),
            FinovaColors.Gray700,
        )
    }
    Text(
        text, style = FinovaType.TextXS, color = color,
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large)).background(background).padding(horizontal = Spacing.S3, vertical = Spacing.S2),
    )
}

@Composable
private fun SignPrompt(onResolve: (asWritten: Boolean) -> Unit) {
    Column(
        verticalArrangement = Arrangement.spacedBy(Spacing.S1),
        modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(CornerRadius.Large)).background(FinovaColors.Gray100).padding(Spacing.S3),
    ) {
        Text(stringResource(R.string.import_review_sign_prompt), style = FinovaType.TextXS, color = FinovaColors.Gray700)
        Row(horizontalArrangement = Arrangement.spacedBy(Spacing.S5)) {
            Text(stringResource(R.string.import_review_sign_prompt_as_written), style = FinovaType.TextSMBold, color = FinovaColors.AccentText,
                modifier = Modifier.clickable { onResolve(true) }.padding(vertical = Spacing.S1))
            Text(stringResource(R.string.import_review_sign_prompt_inverted), style = FinovaType.TextSMBold, color = FinovaColors.AccentText,
                modifier = Modifier.clickable { onResolve(false) }.padding(vertical = Spacing.S1))
        }
    }
}

/** The "Cartões" step mark: the card the row is on ([name]), or null for none. */
private data class CardMark(val name: String?)

/**
 * One proposed transaction. A skipped row is dimmed, never hidden: it must stay visible and reversible.
 * With a [mark] (the "Cartões" step) the round button is a card: filled when the row is on the card.
 */
/** The amount a review row shows: its value with the sign of the resolved direction. */
internal fun importRowShownCents(signedCents: Long, type: TransactionType): Long =
    if (type == TransactionType.Income) kotlin.math.abs(signedCents) else -kotlin.math.abs(signedCents)

@OptIn(androidx.compose.foundation.ExperimentalFoundationApi::class)
@Composable
private fun ReviewRow(
    row: ImportRow,
    title: String,
    category: TransactionCategory,
    type: TransactionType,
    included: Boolean,
    installment: Pair<Int, Int>?,
    currencyCode: String,
    mark: CardMark? = null,
    /** Still waiting for the user's answer; false once a direction was picked. */
    undecided: Boolean = row.disposition is Disposition.NeedsDecision,
    onToggle: () -> Unit,
    onCategory: () -> Unit,
    onTap: () -> Unit,
    /** The long-press menu: rename and category. Null: no menu. */
    onRename: (() -> Unit)? = null,
) {
    val failed = row.disposition.isFailure
    val parsed = row.parsed
    // The resolved direction: after the user flips a row, its sign and colour follow.
    val isIncome = type == TransactionType.Income
    val onCard = mark?.name != null
    var menu by remember { mutableStateOf(false) }
    Box {
        Row(
            verticalAlignment = Alignment.Top,
            modifier = Modifier.fillMaxWidth()
                .background(if (onCard) FinovaColors.MainMagenta.copy(alpha = 0.08f) else Color.Transparent)
                .combinedClickable(
                    onClick = onTap,
                    onLongClick = if (onRename != null && !failed) ({ menu = true }) else null,
                )
                .padding(horizontal = Spacing.S4, vertical = Spacing.S3)
                .alpha(if (mark != null || included || failed) 1f else 0.55f),
        ) {
            when {
                failed -> Icon(Icons.Outlined.ErrorOutline, null, tint = FinovaColors.MainRed, modifier = Modifier.size(24.dp))
                mark != null -> Icon(
                    if (onCard) Icons.Filled.CreditCard else Icons.Outlined.CreditCard,
                    contentDescription = mark.name ?: stringResource(R.string.import_review_a11y_not_on_card),
                    tint = if (onCard) FinovaColors.MainMagenta else FinovaColors.ControlMuted,
                    modifier = Modifier.size(24.dp).clip(RoundedCornerShape(12.dp)).clickable(onClick = onToggle),
                )
                else -> Icon(
                    if (included) Icons.Filled.CheckCircle else Icons.Outlined.Circle,
                    contentDescription = stringResource(if (included) R.string.import_review_a11y_included else R.string.import_review_a11y_excluded),
                    tint = if (included) FinovaColors.MainMagenta else FinovaColors.ControlMuted,
                    modifier = Modifier.size(24.dp).clip(RoundedCornerShape(12.dp)).clickable(onClick = onToggle),
                )
            }
            Spacer(Modifier.width(Spacing.S3))
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Icon(
                        painterResource(category.icon(type)), contentDescription = category.displayName(),
                        tint = if (included || mark != null) FinovaColors.MainMagenta else FinovaColors.ControlMuted,
                        modifier = Modifier.size(20.dp).clickable(enabled = !failed && mark == null, onClick = onCategory),
                    )
                    Spacer(Modifier.width(Spacing.S2))
                    Text(title, style = FinovaType.TitleSM, color = FinovaColors.Gray700, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
                    if (parsed != null) {
                        Spacer(Modifier.width(Spacing.S2))
                        // The sign and the colour both follow the resolved direction (a flipped row too).
                        val cents = importRowShownCents(parsed.signedCents, type)
                        Text(
                            (if (cents > 0) "+" else if (cents < 0) "-" else "") + Money.format(kotlin.math.abs(cents), currencyCode),
                            style = FinovaType.TextSMBold,
                            color = when {
                                !included && mark == null -> FinovaColors.Gray500
                                // Income green, so an expense is red. A skipped row stays grey.
                                else -> FinovaColors.signedAmount(cents)
                            },
                        )
                    }
                }
                Text(
                    if (parsed != null) "${parsed.date.format(DayMonthYear)} · ${category.displayName()}" else row.rawCells.joinToString(" · "),
                    style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                val plain = listOfNotNull(installment?.let { installmentText(it) }, badge(row, usesInstallment = installment != null, undecided = undecided)).joinToString(" · ").ifEmpty { null }
                val text = when {
                    !onCard -> plain
                    // A tied bill payment pays that card's bill; the "left out" note no longer fits.
                    row.disposition is Disposition.StatementPayment -> stringResource(R.string.import_review_bill_paid_on_card, mark!!.name!!)
                    else -> listOfNotNull(stringResource(R.string.import_review_on_card, mark!!.name!!), plain).joinToString(" · ")
                }
                text?.let {
                    Text(
                        it, style = FinovaType.TextXS, maxLines = 2,
                        color = when {
                            failed -> FinovaColors.MainRed
                            onCard -> FinovaColors.MainMagenta
                            else -> FinovaColors.Gray500
                        },
                    )
                }
            }
        }
        if (onRename != null) {
            DropdownMenu(expanded = menu, onDismissRequest = { menu = false }, containerColor = FinovaColors.SheetSurface) {
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.import_review_edit_title)) },
                    leadingIcon = { Icon(Icons.Outlined.Edit, contentDescription = null) },
                    onClick = { menu = false; onRename() },
                )
                DropdownMenuItem(
                    text = { Text(stringResource(R.string.import_review_edit_category)) },
                    leadingIcon = { Icon(Icons.AutoMirrored.Outlined.Label, contentDescription = null) },
                    onClick = { menu = false; onCategory() },
                )
            }
        }
    }
}

/**
 * "Parcela 3/10 · cria as parcelas 1 a 10, cada uma na sua fatura": the whole series is written,
 * past bills too, which the row alone does not show.
 */
@Composable
private fun installmentText(hint: Pair<Int, Int>): String = stringResource(R.string.import_review_installment_series, hint.first, hint.second)

@Composable
private fun badge(row: ImportRow, usesInstallment: Boolean = false, undecided: Boolean = true): String? {
    val parts = mutableListOf<String>()
    // Answered: the row shows its chosen direction, and the question is gone.
    val answered = row.disposition is Disposition.NeedsDecision && !undecided
    if (!answered) when (val disposition = row.disposition) {
        is Disposition.DuplicateExact -> parts += stringResource(R.string.import_review_badge_duplicate_exact)
        is Disposition.DuplicateLikely -> parts += stringResource(R.string.import_review_badge_duplicate_likely, (disposition.similarity * 100).toInt())
        is Disposition.DuplicateInFile -> parts += stringResource(R.string.import_review_badge_duplicate_in_file)
        Disposition.AlreadyImported -> parts += stringResource(R.string.import_review_badge_already_imported)
        Disposition.StatementPayment -> parts += stringResource(R.string.import_review_badge_statement_payment)
        is Disposition.NeedsDecision -> parts += stringResource(
            when (disposition.decision) {
                RowDecision.AmbiguousSign -> R.string.import_review_badge_ambiguous_sign
                RowDecision.AmbiguousDate -> R.string.import_review_badge_ambiguous_date
                RowDecision.DebitAndCreditBothSet -> R.string.import_review_badge_both_columns
            },
        )
        is Disposition.Failed -> parts += when (val error = disposition.error) {
            is RowError.UnparseableDate -> stringResource(R.string.import_review_error_bad_date, error.value)
            is RowError.UnparseableAmount -> stringResource(R.string.import_review_error_bad_amount, error.value)
            RowError.ZeroAmount -> stringResource(R.string.import_review_error_zero_amount)
            is RowError.MissingField -> stringResource(R.string.import_review_error_missing_field)
            RowError.AmountOutOfRange -> stringResource(R.string.import_review_error_amount_out_of_range)
            is RowError.ShortRow -> stringResource(R.string.import_review_error_short_row, error.got, error.expected)
        }
        Disposition.Insert, Disposition.BalanceRow -> Unit
    }
    for (warning in row.warnings) parts += stringResource(
        when (warning) {
            RowWarning.AmountRounded -> R.string.import_review_badge_rounded
            RowWarning.AmbiguousNumberFormat -> R.string.import_review_badge_ambiguous_number
            // On a card the "n/m" mark is used (the series is created), so "ignored" would be false.
            RowWarning.InstallmentHintIgnored -> if (usesInstallment) continue else R.string.import_review_badge_installment_ignored
            RowWarning.TitleWasEmpty -> R.string.import_review_badge_no_description
            RowWarning.DateFarFromOthers -> R.string.import_review_badge_odd_date
            RowWarning.BalanceBreak -> R.string.import_review_badge_balance_break
        },
    )
    return parts.takeIf { it.isNotEmpty() }?.joinToString(" · ")
}
