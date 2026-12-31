/**
 * IMS -> SUPABASE AUTO SYNC FOR MASTER TABS
 *
 * Watches "Vendor Master", "Material Master", "Task Master", "Stage Config", "People",
 * "Access Control" and "Material Quantity Master". When the values on any of them change (typed by hand OR produced by a
 * formula), the new values are sent to Supabase automatically, within about a minute.
 *
 * Why a one-minute check instead of an onEdit trigger: onEdit does NOT fire when a formula
 * result changes or when data is pasted by another script. Comparing a fingerprint of the
 * sheet values every minute catches every kind of change, and it only calls Supabase when
 * something really changed.
 *
 * Manual edits are pushed within a few seconds (installable onEdit trigger). Formula results
 * and script-made changes are caught by the one-minute check (Apps Script time triggers can
 * not run more often than once a minute).
 *
 * Setup (once): run ImsSupabaseSyncAuto_setup() and accept the permissions.
 * Stop: run ImsSupabaseSyncAuto_remove().
 *
 * Requires ImsSupabaseSync.gs in the same project (readers and the Supabase call).
 * Rules are the same as the manual push: Vendor Master and Material Master only ADD new
 * names in Supabase, Task Master is merged the same way as the manual push, People and
 * Stage Config: the sheet value wins, and Access Control is replaced by the sheet.
 * Material Quantity Master: new rows are added and Total Qty / UOM / Status are updated; the
 * Remaining column is never sent as a change (the database always derives it from the entries).
 */

var IMSAUTO_HASH_PROP = 'IMS_AUTO_MASTERS_HASH';

/** Creates a trigger that runs the check every minute (replaces an older one). */
function ImsSupabaseSyncAuto_setup() {
  ImsSupabaseSyncAuto_remove();
  ScriptApp.newTrigger('ImsSupabaseSyncAuto_check').timeBased().everyMinutes(1).create();
  ScriptApp.newTrigger('ImsSupabaseSyncAuto_onEdit')
    .forSpreadsheet(SpreadsheetApp.getActiveSpreadsheet()).onEdit().create();
  // Force the first check to push once so Supabase starts in sync.
  PropertiesService.getScriptProperties().deleteProperty(IMSAUTO_HASH_PROP);
  ImsSupabaseSyncAuto_check();
}

function ImsSupabaseSyncAuto_remove() {
  ScriptApp.getProjectTriggers().forEach(function (t) {
    var h = t.getHandlerFunction();
    if (h === 'ImsSupabaseSyncAuto_check' || h === 'ImsSupabaseSyncAuto_onEdit') ScriptApp.deleteTrigger(t);
  });
}

/** Installable onEdit handler: runs the check right away when one of the watched tabs is edited. */
function ImsSupabaseSyncAuto_onEdit(e) {
  try {
    var name = e && e.range ? e.range.getSheet().getName() : '';
    if (name === 'Vendor Master' || name === 'Material Master' || name === 'Task Master' ||
        name === 'Stage Config' || name === 'People' || name === 'Access Control' ||
        name === 'Material Quantity Master') {
      ImsSupabaseSyncAuto_check();
    }
  } catch (err) {
    Logger.log('Auto sync onEdit failed: ' + err);
  }
}

/** Sends the watched tabs to Supabase only when their values changed since the last run. */
function ImsSupabaseSyncAuto_check() {
  var lock = LockService.getScriptLock();
  if (!lock.tryLock(10000)) return; // another run is in progress
  try {
    var payload = {
      vendors: ImsSupabaseSync_buildSingleColumn_('Vendor Master'),
      materials: ImsSupabaseSync_buildSingleColumn_('Material Master'),
      material_uoms: ImsSupabaseSync_buildMaterialUoms_(),
      tasks: ImsSupabaseSync_buildTasks_(),
      stage_config: ImsSupabaseSync_buildStageConfig_(),
      people: ImsSupabaseSync_buildPeople_()
    };
    // Access Control replaces the whole table in Supabase, so an empty sheet is never sent.
    var access = ImsSupabaseSync_buildAccessControl_();
    if (access.length) payload.access_control = access;
    // Material Quantity Master: the sheet's Remaining column is left out of the fingerprint on purpose,
    // because every pull rewrites it and that would otherwise look like a change each time.
    var qty = ImsSupabaseSync_buildQtyMaster_();
    var qtyForHash = qty.map(function (r) {
      var c = {}; Object.keys(r).forEach(function (k) { if (k !== 'remaining') c[k] = r[k]; }); return c;
    });
    var json = JSON.stringify(payload) + JSON.stringify(qtyForHash);
    var hash = Utilities.base64Encode(
      Utilities.computeDigest(Utilities.DigestAlgorithm.MD5, json, Utilities.Charset.UTF_8));

    var props = PropertiesService.getScriptProperties();
    if (props.getProperty(IMSAUTO_HASH_PROP) === hash) return; // nothing changed

    var res = ImsSupabaseSync_rpc_('ims_sync_masters', { p: payload, overwrite_remaining: false });
    for (var i = 0; i < qty.length; i += IMSSUPABASESYNC_QTY_CHUNK) {
      ImsSupabaseSync_rpc_('ims_sync_masters', { p: { qty_master: qty.slice(i, i + IMSSUPABASESYNC_QTY_CHUNK) }, overwrite_remaining: false });
    }
    props.setProperty(IMSAUTO_HASH_PROP, hash);
    Logger.log('Masters changed - pushed to Supabase: ' + JSON.stringify(res));
  } finally {
    lock.releaseLock();
  }
}


/**
 * One-off helper: adds the Approval Stage columns (one per Material Type) to the Stage Config tab.
 * Headers go to the first free columns after the last project column; the Approval Stage row gets
 * the default approver. Cells that already have a value are never changed.
 * Afterwards you can change any name in the sheet and it reaches Supabase within about a minute.
 */
function ImsSupabaseSyncAuto_addMaterialTypeColumns() {
  var sheet = SpreadsheetApp.getActiveSpreadsheet().getSheetByName('Stage Config');
  if (!sheet) throw new Error('Tab "Stage Config" was not found.');
  var defaults = [
    ['SITE MATERIAL', 'Bikash Haldar'],
    ['IT MATERIAL', 'Deepan Mukherjee'],
    ['HR & ADMIN MATERIAL', 'Bondita Phukon'],
    ['SALES & MARKETING MATERIAL', 'Purbasha Mukherjee Chakraborty'],
    ['ACCOUNTS MATERIAL', 'Amar Sharma'],
    ['LEGAL MATERIAL', 'Abhradeep Sinha']
  ];
  var lastCol = sheet.getLastColumn();
  var header = sheet.getRange(1, 1, 1, lastCol).getValues()[0];
  var keys = sheet.getRange(1, 2, sheet.getLastRow(), 1).getValues();
  var approvalRow = 0;
  for (var r = 0; r < keys.length; r++) {
    if (String(keys[r][0]).trim() === 'approval') { approvalRow = r + 1; break; }
  }
  if (!approvalRow) throw new Error('No row with Stage Key "approval" in Stage Config.');
  defaults.forEach(function (d) {
    var col = 0;
    for (var c = 0; c < header.length; c++) {
      if (String(header[c]).trim().toUpperCase() === d[0]) { col = c + 1; break; }
    }
    if (!col) {
      col = header.length + 1;
      header.push(d[0]);
      var h = sheet.getRange(1, col);
      h.setValue(d[0]);
      sheet.getRange(1, lastCol).copyTo(h, SpreadsheetApp.CopyPasteType.PASTE_FORMAT, false);
    }
    var cell = sheet.getRange(approvalRow, col);
    if (String(cell.getValue()).trim() === '') cell.setValue(d[1]);
  });
  SpreadsheetApp.getActiveSpreadsheet().toast('Material Type columns added to Stage Config.', 'IMS Sync', 6);
}