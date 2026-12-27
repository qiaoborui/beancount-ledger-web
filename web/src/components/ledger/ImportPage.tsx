"use client";

import { useEffect, useMemo, useRef, useState } from "react";
import { AlertTriangle, ArrowRight, CalendarClock, Check, CheckCircle, ChevronDown, ChevronUp, Download, ExternalLink, FileArchive, FileSpreadsheet, FileText, FileUp, Inbox, Loader2, Mail, Pencil, Plus, RefreshCw, ShieldCheck, Tag, Trash2, UploadCloud } from "lucide-react";
import { ApiResponseError, fetchJson } from "@/lib/clientFetch";
import i18n from "@/i18n";
import { activeApiEndpointRequestUrl, apiEndpointScopedStorageKey } from "@/lib/apiEndpoints";
import { formatMoney } from "@/lib/money";
import { cn } from "@/lib/utils";
import { PostDateBackfillPanel } from "./PostDateBackfillPanel";
import { duplicateHintLabel, ImportPostDateMatchPanel, initialImportEntries, restoreImportEntry, type ImportDuplicateHint, type ImportPostDateFill } from "./ImportPostDateMatchPanel";
import { Alert } from "@/components/ui/alert";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { formatAccountOptionLabel } from "./accountDisplay";
import { MobileSheet } from "./MobileSheet";

type Provider = "alipay" | "alipay-small-purse" | "wechat" | "meituan" | "cmb" | "ccb-credit" | "hsbchk-credit" | "cmb-checking";
type ProviderOverride = "auto" | Provider;
type ProviderChoice = { value: ProviderOverride; labelKey: string; detailKey: string; acceptKey: string };
type ImportProviderInfo = { id: Provider; label: string; detail: string; extensions: string[]; accept: string; engine?: string };

type AccountOption = { account: string; alias?: string | null; label: string; group: string; active: boolean };
type ImportPosting = { account: string; amount: string; currency: string; priceKind?: "unit" | "total"; priceAmount?: string; priceCurrency?: string };
type ImportEntry = {
  id: string;
  date: string;
  flag: "*" | "!";
  payee: string;
  narration: string;
  source?: string;
  orderId?: string;
  merchantId?: string;
  payTime?: string;
  method?: string;
  txType?: string;
  status?: string;
  type?: string;
  categoryAccount: string;
  fundingAccount: string;
  amount: number;
  currency: string;
  tags?: string[];
  metadata: Record<string, string>;
  postings: ImportPosting[];
  duplicateHint?: ImportDuplicateHint;
};

type ImportPreview = {
  importId: string;
  provider: Provider;
  providerDetection: { provider: Provider; reason: string; confidence: "high" | "medium" | "low" };
  originalFilename: string;
  generatedBean: string;
  dedupReport: string;
  entries: ImportEntry[];
  accountOptions: AccountOption[];
  candidateCount: number;
  rawRowCount: number;
  filteredRowCount: number;
  generatedCount: number;
  excludedRowCount: number;
  skippedDuplicateCount: number;
  dateStart: string | null;
  dateEnd: string | null;
  warnings: string[];
  postDateFills?: ImportPostDateFill[];
  error?: string;
};

type CommitResult = { ok?: boolean; outputFile?: string; includeFile?: string; documentFile?: string; count?: number; postDateFillCount?: number; beanText?: string; error?: string };
type ImportDocument = { path: string; name: string; year: string; ext: string; provider?: string; dateStart?: string; dateEnd?: string; size: number; modTime: string };
type ImportDraft = {
  savedAt: number;
  providerOverride: ProviderOverride;
  alipayFundRounding: boolean;
  preview: ImportPreview;
  entries: ImportEntry[];
  excludedPostDateFills?: string[];
};
type GmailImportStatus = { configured: boolean; connected: boolean; email?: string; label?: string; watchExpiration?: number; lastSyncAt?: string | null; lastError?: string | null; allowedSenders?: string[]; oauthRedirectUrl?: string };
type GmailPendingImport = { id: string; importId?: string; messageId: string; sender: string; subject: string; receivedAt: string; filename: string; provider?: Provider; candidateCount: number; status: "processing" | "ready" | "failed" | "committing" | "committed" | "dismissed"; error?: string; createdAt: string; updatedAt: string };

const importDraftKey = "ledger_import_review_draft";
const gmailAutomationRefreshIntervalMs = 10_000;

const fallbackProviderChoices: ProviderChoice[] = [
  { value: "auto", labelKey: "importPage.autoDetect", detailKey: "importPage.autoDetectDetail", acceptKey: "importPage.autoDetectAccept" },
  { value: "alipay", labelKey: "importPage.alipay", detailKey: "importPage.alipayDetail", acceptKey: "importPage.alipayAccept" },
  { value: "alipay-small-purse", labelKey: "importPage.alipaySmallPurse", detailKey: "importPage.alipaySmallPurseDetail", acceptKey: "importPage.alipaySmallPurseAccept" },
  { value: "wechat", labelKey: "importPage.wechat", detailKey: "importPage.wechatDetail", acceptKey: "importPage.wechatAccept" },
  { value: "meituan", labelKey: "importPage.meituan", detailKey: "importPage.meituanDetail", acceptKey: "importPage.meituanAccept" },
  { value: "cmb", labelKey: "importPage.cmb", detailKey: "importPage.cmbDetail", acceptKey: "importPage.cmbAccept" },
  { value: "ccb-credit", labelKey: "importPage.ccbCredit", detailKey: "importPage.ccbCreditDetail", acceptKey: "importPage.ccbCreditAccept" },
  { value: "hsbchk-credit", labelKey: "importPage.hsbchkCredit", detailKey: "importPage.hsbchkCreditDetail", acceptKey: "importPage.hsbchkCreditAccept" },
  { value: "cmb-checking", labelKey: "importPage.cmbChecking", detailKey: "importPage.cmbCheckingDetail", acceptKey: "importPage.cmbCheckingAccept" },
];

export function providerChoicesFromAPI(providers: ImportProviderInfo[]): ProviderChoice[] {
  if (!providers.length) return fallbackProviderChoices;
  return [
    fallbackProviderChoices[0],
    ...providers.map((provider) => {
      const localized = fallbackProviderChoices.find((choice) => choice.value === provider.id);
      return {
        value: provider.id,
        labelKey: localized?.labelKey ?? provider.label,
        detailKey: localized?.detailKey ?? provider.detail,
        acceptKey: localized?.acceptKey ?? (provider.accept || provider.extensions.join(" / ")),
      };
    }),
  ];
}

function providerChoiceEntry(provider: Provider, choices: ProviderChoice[]) {
  return choices.find((choice) => choice.value === provider) ?? fallbackProviderChoices.find((choice) => choice.value === provider);
}

function providerLabel(provider: Provider, choices: ProviderChoice[]) {
  const choice = providerChoiceEntry(provider, choices);
  return choice ? i18n.t(choice.labelKey) : provider;
}

function providerChoiceLabel(choice: ProviderChoice) {
  return i18n.t(choice.labelKey);
}

function providerChoiceDetail(choice: ProviderChoice) {
  return i18n.t(choice.detailKey);
}

function providerChoiceAccept(choice: ProviderChoice) {
  return i18n.t(choice.acceptKey);
}

function isProvider(value: string | undefined): value is Provider {
  return value === "alipay" || value === "alipay-small-purse" || value === "wechat" || value === "meituan" || value === "cmb" || value === "ccb-credit" || value === "hsbchk-credit" || value === "cmb-checking";
}

function importDocumentCoverageValue(document: ImportDocument) {
  if (document.dateEnd) return document.dateEnd;
  if (document.dateStart) return document.dateStart;
  return "";
}

function compareImportDocumentCoverage(left: ImportDocument, right: ImportDocument) {
  const leftCoverage = importDocumentCoverageValue(left);
  const rightCoverage = importDocumentCoverageValue(right);
  if (leftCoverage !== rightCoverage) return leftCoverage.localeCompare(rightCoverage);
  return new Date(left.modTime).getTime() - new Date(right.modTime).getTime();
}

export function latestImportDocumentsByProvider(documents: ImportDocument[]) {
  const latest: Partial<Record<Provider, ImportDocument>> = {};
  for (const document of documents) {
    if (!isProvider(document.provider)) continue;
    const current = latest[document.provider];
    if (!current || compareImportDocumentCoverage(document, current) > 0) {
      latest[document.provider] = document;
    }
  }
  return latest;
}

export function importActionFeedback(error: unknown) {
  if (error instanceof ApiResponseError && error.status === 423) return i18n.t("importPage.lockedFeedback");
  return error instanceof Error ? error.message : String(error);
}

export function reviewableGmailPendingImports(items: GmailPendingImport[]) {
  return items.filter((item) => item.status === "ready" || item.status === "failed");
}

export function gmailPendingImportActions(status: GmailPendingImport["status"]) {
  return {
    retry: status === "failed",
    review: status === "ready",
    dismiss: status === "ready" || status === "failed",
  };
}

export function gmailPendingRetryURL(id: string) {
  return `/api/integrations/gmail/sync?pendingId=${encodeURIComponent(id)}`;
}

function formatImportTotals(entries: ImportEntry[]) {
  const totals = new Map<string, number>();
  for (const entry of entries) {
    totals.set(entry.currency, (totals.get(entry.currency) ?? 0) + entry.amount);
  }
  const parts = Array.from(totals.entries())
    .sort(([left], [right]) => left.localeCompare(right))
    .map(([currency, amount]) => formatMoney(amount, currency));
  return parts.length ? parts.join(" / ") : formatMoney(0, "CNY");
}

function confidenceLabel(confidence: ImportPreview["providerDetection"]["confidence"]) {
  if (confidence === "high") return i18n.t("importPage.confidenceHigh");
  if (confidence === "medium") return i18n.t("importPage.confidenceMedium");
  return i18n.t("importPage.confidenceLow");
}

function fileSize(bytes: number) {
  if (bytes < 1024) return `${bytes} B`;
  if (bytes < 1024 * 1024) return `${(bytes / 1024).toFixed(1)} KB`;
  return `${(bytes / 1024 / 1024).toFixed(1)} MB`;
}

function formatDraftSavedAt(savedAt: number | null) {
  if (!savedAt) return "";
  return new Date(savedAt).toLocaleString(i18n.language, { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" });
}

function readImportDraft(): ImportDraft | null {
  if (typeof window === "undefined") return null;
  try {
    const scopedKey = apiEndpointScopedStorageKey(importDraftKey);
    const scoped = localStorage.getItem(scopedKey);
    const raw = scoped ?? localStorage.getItem(importDraftKey);
    if (!raw) return null;
    const draft = JSON.parse(raw) as Partial<ImportDraft>;
    if (!draft.preview?.importId || !Array.isArray(draft.entries)) return null;
    const normalized = {
      savedAt: typeof draft.savedAt === "number" ? draft.savedAt : Date.now(),
      providerOverride: draft.providerOverride ?? "auto",
      alipayFundRounding: Boolean(draft.alipayFundRounding),
      preview: draft.preview,
      entries: draft.entries,
      excludedPostDateFills: Array.isArray(draft.excludedPostDateFills) ? draft.excludedPostDateFills : [],
    } satisfies ImportDraft;
    if (!scoped) {
      try {
        localStorage.setItem(scopedKey, JSON.stringify(normalized));
        if (localStorage.getItem(scopedKey)) localStorage.removeItem(importDraftKey);
      } catch {
        // Keep using the legacy draft until scoped storage is writable.
      }
    }
    return normalized;
  } catch {
    return null;
  }
}

function writeImportDraft(draft: ImportDraft | null) {
  if (typeof window === "undefined") return;
  try {
    const scopedKey = apiEndpointScopedStorageKey(importDraftKey);
    if (!draft) {
      localStorage.removeItem(scopedKey);
      localStorage.removeItem(importDraftKey);
    } else {
      localStorage.setItem(scopedKey, JSON.stringify(draft));
    }
  } catch {
    // Storage can be unavailable or full for large imports; the in-memory review still works.
  }
}

/** A ZIP, a PDF, or an email with either attached can be locked. */
function mayNeedPassword(name: string) {
  return /\.(zip|pdf|eml)$/i.test(name);
}

export function createImportPreviewForm(providerOverride: ProviderOverride, file: File, alipayFundRounding: boolean, archivePassword: string) {
  const form = new FormData();
  if (providerOverride !== "auto") form.set("provider", providerOverride);
  form.set("file", file);
  form.set("alipayFundRounding", String(alipayFundRounding));
  if (mayNeedPassword(file.name) && archivePassword !== "") form.set("archivePassword", archivePassword);
  return form;
}

export function ImportPage({ onImported, showToast }: { onImported?: () => void; showToast: (kind: "info" | "success" | "error", text: string) => void }) {
  const inputRef = useRef<HTMLInputElement | null>(null);
  const reviewDetailRef = useRef<HTMLElement | null>(null);
  const draftHydratedRef = useRef(false);
  const [providerOverride, setProviderOverride] = useState<ProviderOverride>("auto");
  const [file, setFile] = useState<File | null>(null);
  const [archivePassword, setArchivePassword] = useState("");
  const [dragActive, setDragActive] = useState(false);
  const [alipayFundRounding, setAlipayFundRounding] = useState(false);
  const [preview, setPreview] = useState<ImportPreview | null>(null);
  const [entries, setEntries] = useState<ImportEntry[]>([]);
  const [commitResult, setCommitResult] = useState<CommitResult | null>(null);
  const [successDialogOpen, setSuccessDialogOpen] = useState(false);
  const [loading, setLoading] = useState(false);
  const [committing, setCommitting] = useState(false);
  const [providerOpen, setProviderOpen] = useState(false);
  const [advancedOpen, setAdvancedOpen] = useState(false);
  const [rawOpen, setRawOpen] = useState(false);
  const [reviewOpen, setReviewOpen] = useState(false);
  const [discardDialogOpen, setDiscardDialogOpen] = useState(false);
  const [providerChoices, setProviderChoices] = useState<ProviderChoice[]>(fallbackProviderChoices);
  const [selectedEntryId, setSelectedEntryId] = useState("");
  const [selectedTagEntryIds, setSelectedTagEntryIds] = useState<Set<string>>(new Set());
  const [excludedFillIds, setExcludedFillIds] = useState<Set<string>>(new Set());
  const [bulkTagInput, setBulkTagInput] = useState("");
  const [draftSavedAt, setDraftSavedAt] = useState<number | null>(null);
  const [importDocuments, setImportDocuments] = useState<ImportDocument[]>([]);
  const [documentsLoading, setDocumentsLoading] = useState(false);
  const [documentsError, setDocumentsError] = useState("");
  const [gmailStatus, setGmailStatus] = useState<GmailImportStatus | null>(null);
  const [pendingImports, setPendingImports] = useState<GmailPendingImport[]>([]);
  const [gmailLoading, setGmailLoading] = useState(false);
  const [activePendingId, setActivePendingId] = useState("");

  const accountOptions = useMemo(() => {
    const accounts = preview?.accountOptions ?? [];
    return accounts.filter((account) => account.active);
  }, [preview]);
  const selectedEntry = useMemo(() => entries.find((entry) => entry.id === selectedEntryId) ?? entries[0] ?? null, [entries, selectedEntryId]);
  const selectedTagEntryCount = selectedTagEntryIds.size;
  const allEntriesSelectedForTags = entries.length > 0 && entries.every((entry) => selectedTagEntryIds.has(entry.id));

  const selectedProvider = providerChoices.find((choice) => choice.value === providerOverride) ?? providerChoices[0];
  const hasCommitted = commitResult?.ok === true;
  const invalidEntryCount = useMemo(() => entries.filter(importEntryHasReviewError).length, [entries]);
  const canCommit = Boolean(preview) && invalidEntryCount === 0 && !committing && !hasCommitted;
  const originalEntryCount = preview?.entries.length ?? 0;
  const removedEntryCount = Math.max(0, originalEntryCount - entries.length);
  const selectedEntryIndex = selectedEntry ? entries.findIndex((entry) => entry.id === selectedEntry.id) : -1;
  const reviewTotalAmount = useMemo(() => formatImportTotals(entries), [entries]);
  const postDateFills = preview?.postDateFills ?? [];
  const hintedEntries = useMemo(() => (preview?.entries ?? []).filter((entry) => entry.duplicateHint), [preview]);
  const activeEntryIds = useMemo(() => new Set(entries.map((entry) => entry.id)), [entries]);
  const isRestoredDraft = Boolean(preview) && !file && !hasCommitted;
  const importStage = hasCommitted ? "done" : preview ? "review" : file ? "ready" : "empty";
  const latestImportsByProvider = useMemo(() => latestImportDocumentsByProvider(importDocuments), [importDocuments]);
  const reviewablePendingImports = useMemo(() => reviewableGmailPendingImports(pendingImports), [pendingImports]);
  const takesPassword = file ? mayNeedPassword(file.name) : false;

  function reportActionError(error: unknown) {
    showToast("error", importActionFeedback(error));
  }

  useEffect(() => {
    const draft = readImportDraft();
    if (!draft) return;
    setProviderOverride(draft.providerOverride);
    setAlipayFundRounding(draft.alipayFundRounding);
    setPreview(draft.preview);
    setEntries(draft.entries);
    setExcludedFillIds(new Set(draft.excludedPostDateFills ?? []));
    setSelectedEntryId(draft.entries[0]?.id ?? "");
    setDraftSavedAt(draft.savedAt);
    draftHydratedRef.current = true;
  }, []);

  useEffect(() => {
    let cancelled = false;
    fetchJson<{ providers: ImportProviderInfo[] }>("/api/ledger/imports/providers", undefined, { providers: [] }, { kind: "auth" })
      .then((data) => {
        if (!cancelled) setProviderChoices(providerChoicesFromAPI(data.providers ?? []));
      })
      .catch(() => {
        if (!cancelled) setProviderChoices(fallbackProviderChoices);
      });
    return () => {
      cancelled = true;
    };
  }, []);

  useEffect(() => {
    void loadImportDocuments();
    void loadGmailAutomation();
  }, []);

  useEffect(() => {
    if (!gmailStatus?.connected) return;
    const refresh = () => {
      if (document.visibilityState === "visible") void loadGmailAutomation();
    };
    const interval = window.setInterval(refresh, gmailAutomationRefreshIntervalMs);
    document.addEventListener("visibilitychange", refresh);
    return () => {
      window.clearInterval(interval);
      document.removeEventListener("visibilitychange", refresh);
    };
  }, [gmailStatus?.connected]);

  useEffect(() => {
    if (!preview || hasCommitted) return;
    if (draftHydratedRef.current) {
      draftHydratedRef.current = false;
      return;
    }
    const savedAt = Date.now();
    setDraftSavedAt(savedAt);
    writeImportDraft({ savedAt, providerOverride, alipayFundRounding, preview, entries, excludedPostDateFills: [...excludedFillIds] });
  }, [alipayFundRounding, entries, excludedFillIds, hasCommitted, preview, providerOverride]);

  useEffect(() => {
    if (entries.length === 0) {
      if (selectedEntryId) setSelectedEntryId("");
      return;
    }
    if (!selectedEntryId || !entries.some((entry) => entry.id === selectedEntryId)) {
      setSelectedEntryId(entries[0].id);
    }
  }, [entries, selectedEntryId]);

  function postingAccountOptions(entry: ImportEntry) {
    const currentAccounts = new Set([...entry.postings.map((posting) => posting.account), entry.categoryAccount, entry.fundingAccount].filter(Boolean));
    const options = [...accountOptions];
    for (const account of currentAccounts) {
      if (options.some((option) => option.account === account)) continue;
      options.push(preview?.accountOptions.find((option) => option.account === account) ?? { account, label: account, group: "current", active: true });
    }
    return options;
  }

  function accountDisplayName(account: string) {
    if (!account) return "-";
    const option = preview?.accountOptions.find((item) => item.account === account);
    return option ? formatAccountOptionLabel(option.account, option.label, option.alias) : account;
  }

  function resetForFile(next: File | null) {
    setFile(next);
    setArchivePassword("");
    setPreview(null);
    setEntries([]);
    setSelectedEntryId("");
    setSelectedTagEntryIds(new Set());
    setExcludedFillIds(new Set());
    setBulkTagInput("");
    setCommitResult(null);
    setSuccessDialogOpen(false);
    setReviewOpen(false);
    setDraftSavedAt(null);
    setActivePendingId("");
    writeImportDraft(null);
  }

  function clearImportState() {
    setFile(null);
    setArchivePassword("");
    if (inputRef.current) inputRef.current.value = "";
    setPreview(null);
    setEntries([]);
    setSelectedEntryId("");
    setSelectedTagEntryIds(new Set());
    setExcludedFillIds(new Set());
    setBulkTagInput("");
    setCommitResult(null);
    setSuccessDialogOpen(false);
    setReviewOpen(false);
    setRawOpen(false);
    setDraftSavedAt(null);
    setDiscardDialogOpen(false);
    setActivePendingId("");
    writeImportDraft(null);
  }

  async function generatePreview() {
    if (!file) {
      showToast("error", i18n.t("importPage.selectFileFirst"));
      return;
    }
    setLoading(true);
    setPreview(null);
    setEntries([]);
    setSelectedEntryId("");
    setSelectedTagEntryIds(new Set());
    setExcludedFillIds(new Set());
    setBulkTagInput("");
    setCommitResult(null);
    setSuccessDialogOpen(false);
    try {
      const form = createImportPreviewForm(providerOverride, file, alipayFundRounding, archivePassword);
      setArchivePassword("");
      const data = await fetchJson<ImportPreview>("/api/ledger/imports/preview", { method: "POST", body: form }, undefined, { kind: "write" });
      setPreview(data);
      const initialEntries = initialImportEntries(data.entries);
      setEntries(initialEntries);
      setSelectedEntryId(initialEntries[0]?.id ?? "");
      setDraftSavedAt(Date.now());
      setReviewOpen(true);
    } catch (err) {
      reportActionError(err);
    } finally {
      setLoading(false);
    }
  }

  async function commitImport() {
    if (!preview) return;
    setCommitting(true);
    setCommitResult(null);
    setSuccessDialogOpen(false);
    try {
      const data = await fetchJson<CommitResult>("/api/ledger/imports/commit", {
        method: "POST",
        headers: { "Content-Type": "application/json" },
        body: JSON.stringify({ importId: preview.importId, provider: preview.provider, entries, alipayFundRounding, excludedPostDateFills: [...excludedFillIds] }),
      }, undefined, { kind: "write" });
      setCommitResult(data);
      setReviewOpen(false);
      setSuccessDialogOpen(true);
      writeImportDraft(null);
      setDraftSavedAt(null);
      void loadImportDocuments();
      void loadGmailAutomation();
      onImported?.();
    } catch (err) {
      reportActionError(err);
    } finally {
      setCommitting(false);
    }
  }

  function updateEntry(id: string, patch: Partial<ImportEntry>) {
    setEntries((current) => current.map((entry) => (entry.id === id ? { ...entry, ...patch } : entry)));
  }

  function updatePosting(id: string, index: number, patch: Partial<ImportPosting>) {
    setEntries((current) => current.map((entry) => (entry.id === id ? updateImportPosting(entry, index, patch) : entry)));
  }

  function addPosting(id: string) {
    setEntries((current) => current.map((entry) => (entry.id === id ? appendImportPosting(entry) : entry)));
  }

  function removePosting(id: string, index: number) {
    setEntries((current) => current.map((entry) => (entry.id === id ? removeImportPosting(entry, index) : entry)));
  }

  function removeEntry(id: string) {
    setSelectedTagEntryIds((current) => {
      const next = new Set(current);
      next.delete(id);
      return next;
    });
    setEntries((current) => {
      const next = current.filter((entry) => entry.id !== id);
      if (selectedEntryId === id) setSelectedEntryId(next[0]?.id ?? "");
      return next;
    });
  }

  function restoreEntry(id: string) {
    if (!preview) return;
    setEntries((current) => restoreImportEntry(preview.entries, current, id));
    setSelectedEntryId(id);
  }

  function togglePostDateFill(id: string, included: boolean) {
    setExcludedFillIds((current) => {
      const next = new Set(current);
      if (included) next.delete(id);
      else next.add(id);
      return next;
    });
  }

  function toggleTagEntry(id: string, checked: boolean) {
    setSelectedTagEntryIds((current) => {
      const next = new Set(current);
      if (checked) next.add(id);
      else next.delete(id);
      return next;
    });
  }

  function toggleAllTagEntries(checked: boolean) {
    setSelectedTagEntryIds(checked ? new Set(entries.map((entry) => entry.id)) : new Set());
  }

  function applyBulkImportTags(mode: "add" | "remove") {
    const tags = normalizeImportTags(bulkTagInput.split(/[\s,]+/));
    if (!selectedTagEntryIds.size) {
      showToast("info", i18n.t("importPage.selectTransactionsForTags"));
      return;
    }
    if (!tags.length || tags.length > 50 || tags.some((tag) => tag.length > 64 || !importTagPattern.test(tag))) {
      showToast("error", i18n.t("importPage.tagFormatError"));
      return;
    }
    const selected = selectedTagEntryIds;
    const changed = new Set(tags);
    setEntries((current) => current.map((entry) => {
      if (!selected.has(entry.id)) return entry;
      const existing = normalizeImportTags(entry.tags ?? []);
      return {
        ...entry,
        tags: mode === "add" ? normalizeImportTags([...existing, ...tags]) : existing.filter((tag) => !changed.has(tag)),
      };
    }));
    setBulkTagInput("");
    showToast("success", i18n.t(mode === "add" ? "importPage.tagsAdded" : "importPage.tagsRemoved", { count: selected.size }));
  }

  function selectEntryOffset(offset: number) {
    if (!entries.length) return;
    const index = selectedEntryIndex < 0 ? 0 : selectedEntryIndex;
    const next = entries[(index + offset + entries.length) % entries.length];
    if (next) setSelectedEntryId(next.id);
  }

  function selectReviewEntry(id: string) {
    setSelectedEntryId(id);
    if (typeof window !== "undefined" && window.innerWidth < 1280) {
      window.requestAnimationFrame(() => reviewDetailRef.current?.scrollIntoView({ block: "start", behavior: "smooth" }));
    }
  }

  async function loadImportDocuments(notifyOnError = false) {
    setDocumentsLoading(true);
    setDocumentsError("");
    try {
      const data = await fetchJson<{ documents: ImportDocument[] }>("/api/ledger/imports/documents", undefined, { documents: [] }, { kind: "auth" });
      setImportDocuments(data.documents ?? []);
    } catch (err) {
      if (notifyOnError) reportActionError(err);
      else setDocumentsError(importActionFeedback(err));
    } finally {
      setDocumentsLoading(false);
    }
  }

  async function loadGmailAutomation(notifyOnError = false): Promise<boolean> {
    try {
      const status = await fetchJson<GmailImportStatus>("/api/integrations/gmail/status", undefined, { configured: false, connected: false }, { kind: "auth" });
      setGmailStatus(status);
      const pending = await fetchJson<{ items: GmailPendingImport[] }>("/api/ledger/imports/pending", undefined, { items: [] }, { kind: "auth" });
      setPendingImports(pending.items ?? []);
      return true;
    } catch (err) {
      if (notifyOnError) reportActionError(err);
      return false;
    }
  }

  async function connectGmail() {
    setGmailLoading(true);
    try {
      const data = await fetchJson<{ url?: string }>("/api/integrations/gmail/connect", { method: "POST" }, undefined, { kind: "write" });
      if (!data.url) throw new Error(i18n.t("importPage.gmailAuthFailed"));
      window.location.assign(data.url);
    } catch (err) {
      reportActionError(err);
      setGmailLoading(false);
    }
  }

  async function syncGmail() {
    setGmailLoading(true);
    try {
      await fetchJson<{ ok?: boolean }>("/api/integrations/gmail/sync", { method: "POST" }, undefined, { kind: "write" });
      if (await loadGmailAutomation(true)) showToast("success", i18n.t("importPage.gmailSyncDone"));
    } catch (err) {
      reportActionError(err);
    } finally {
      setGmailLoading(false);
    }
  }

  async function disconnectGmail() {
    if (typeof window !== "undefined" && !window.confirm(i18n.t("importPage.disconnectConfirm"))) return;
    setGmailLoading(true);
    try {
      await fetchJson<{ ok?: boolean }>("/api/integrations/gmail", { method: "DELETE" }, undefined, { kind: "write" });
      setPendingImports([]);
      if (await loadGmailAutomation(true)) showToast("success", i18n.t("importPage.gmailDisconnected"));
    } catch (err) {
      reportActionError(err);
    } finally {
      setGmailLoading(false);
    }
  }

  async function openPendingImport(item: GmailPendingImport) {
    if (item.status !== "ready") return;
    setGmailLoading(true);
    try {
      const data = await fetchJson<{ item?: GmailPendingImport; preview?: ImportPreview }>(`/api/ledger/imports/pending/${encodeURIComponent(item.id)}`, undefined, undefined, { kind: "write" });
      if (!data.preview?.importId) throw new Error(i18n.t("importPage.previewNotFound"));
      setFile(null);
      setPreview(data.preview);
      const initialEntries = initialImportEntries(data.preview.entries);
      setEntries(initialEntries);
      setSelectedEntryId(initialEntries[0]?.id ?? "");
      setSelectedTagEntryIds(new Set());
      setExcludedFillIds(new Set());
      setBulkTagInput("");
      setCommitResult(null);
      setSuccessDialogOpen(false);
      setDraftSavedAt(Date.now());
      setActivePendingId(item.id);
      setReviewOpen(true);
    } catch (err) {
      reportActionError(err);
    } finally {
      setGmailLoading(false);
    }
  }

  async function dismissPendingImport(item: GmailPendingImport) {
    setGmailLoading(true);
    try {
      await fetchJson<{ ok?: boolean }>(`/api/ledger/imports/pending/${encodeURIComponent(item.id)}`, { method: "DELETE" }, undefined, { kind: "write" });
      if (await loadGmailAutomation(true)) showToast("success", i18n.t("importPage.pendingDismissed"));
    } catch (err) {
      reportActionError(err);
    } finally {
      setGmailLoading(false);
    }
  }

  async function retryPendingImport(item: GmailPendingImport) {
    setGmailLoading(true);
    try {
      await fetchJson<{ ok?: boolean; item?: GmailPendingImport }>(gmailPendingRetryURL(item.id), { method: "POST" }, undefined, { kind: "write" });
      if (await loadGmailAutomation(true)) showToast("success", i18n.t("importPage.reparseDone"));
    } catch (err) {
      await loadGmailAutomation();
      reportActionError(err);
    } finally {
      setGmailLoading(false);
    }
  }

  function updateMetadata(id: string, key: string, value: string) {
    setEntries((current) => current.map((entry) => (entry.id === id ? { ...entry, metadata: { ...entry.metadata, [key]: value } } : entry)));
  }

  function renderPrimaryActions() {
    if (hasCommitted) {
      return (
        <div className="grid gap-2">
          <Button className="w-full" size="lg" onClick={() => setReviewOpen(true)}>
            <CheckCircle className="h-4 w-4" />
            {i18n.t("importPage.viewResult")}
          </Button>
          <Button className="w-full" variant="outline" onClick={clearImportState}>
            <FileUp className="h-4 w-4" />
            {i18n.t("importPage.importNewBill")}
          </Button>
        </div>
      );
    }
    if (preview) {
      return (
        <div className="grid gap-2">
          <Button className="w-full" size="lg" onClick={() => setReviewOpen(true)}>
            <ShieldCheck className="h-4 w-4" />
            {i18n.t("importPage.continueReview")}
          </Button>
          <div className="grid grid-cols-2 gap-2">
            <Button className="min-w-0" variant="outline" onClick={generatePreview} disabled={loading || !file}>
              {loading ? <Loader2 className="h-4 w-4 animate-spin" /> : <FileUp className="h-4 w-4" />}
              {i18n.t("importPage.rePreview")}
            </Button>
            <Button className="min-w-0 border-line text-stone hover:text-destructive" variant="outline" onClick={() => setDiscardDialogOpen(true)} disabled={loading || committing}>
              <Trash2 className="h-4 w-4" />
              {i18n.t("importPage.discardDraft")}
            </Button>
          </div>
          {!file ? <div className="text-center text-xs leading-5 text-stone">{i18n.t("importPage.rePreviewHint")}</div> : null}
        </div>
      );
    }
    return (
      <Button className="w-full" size="lg" onClick={generatePreview} disabled={loading || !file}>
        {loading ? <Loader2 className="h-4 w-4 animate-spin" /> : <FileUp className="h-4 w-4" />}
        {i18n.t("importPage.generatePreview")}
      </Button>
    );
  }

  return (
    <div className="min-w-0 overflow-hidden bg-panel">
      <section data-import-automation-strip="true" className="border border-line bg-panel md:border-x-0">
          <div className="flex flex-col gap-3 px-4 py-3 sm:flex-row sm:items-center sm:justify-between sm:px-5">
            <div className="min-w-0">
              <div className="flex items-center gap-2 font-medium text-ink"><Mail className="h-4 w-4 text-brand" />{i18n.t("importPage.gmailAutoBills")}</div>
              <div className="mt-1 text-sm text-stone">
                {gmailStatus?.connected ? i18n.t("importPage.gmailConnectedDesc", { email: gmailStatus.email, label: gmailStatus.label }) : gmailStatus?.configured ? i18n.t("importPage.gmailWaitingDesc", { label: gmailStatus.label }) : i18n.t("importPage.gmailNotConfigured")}
              </div>
            </div>
            <div className="flex flex-wrap gap-2">
              {gmailStatus?.connected ? (
                <>
                  <Button variant="outline" onClick={() => void syncGmail()} disabled={gmailLoading}>
                    {gmailLoading ? <Loader2 className="h-4 w-4 animate-spin" /> : <RefreshCw className="h-4 w-4" />}{i18n.t("importPage.syncNow")}
                  </Button>
                  <Button variant="outline" onClick={() => void disconnectGmail()} disabled={gmailLoading}>
                    <Trash2 className="h-4 w-4" />{i18n.t("importPage.disconnect")}
                  </Button>
                </>
              ) : (
                <Button onClick={() => void connectGmail()} disabled={gmailLoading || !gmailStatus?.configured}>
                  {gmailLoading ? <Loader2 className="h-4 w-4 animate-spin" /> : <Mail className="h-4 w-4" />}{i18n.t("importPage.connectGmail")}
                </Button>
              )}
            </div>
          </div>
          {gmailStatus?.lastError ? <Alert variant="destructive" className="mx-4 mb-3 sm:mx-5"><AlertTriangle className="h-4 w-4" /><span>{gmailStatus.lastError}</span></Alert> : null}
          {reviewablePendingImports.length > 0 ? (
            <div className="divide-y divide-line border-t border-line">
              {reviewablePendingImports.map((item) => {
                const actions = gmailPendingImportActions(item.status);
                const sensitiveDetailsLocked = !item.sender && !item.subject && !item.filename;
                return (
                  <div key={item.id} className="flex min-w-0 flex-col gap-3 bg-panel px-4 py-3 sm:flex-row sm:items-center sm:px-5">
                    <Inbox className="h-5 w-5 shrink-0 text-brand" />
                    <div className="min-w-0 flex-1">
                      <div className="flex min-w-0 flex-wrap items-center gap-2">
                        <Badge variant={item.status === "ready" ? "outline" : "destructive"}>{item.status === "ready" ? i18n.t("importPage.pendingReviewBadge") : i18n.t("importPage.parseFailedBadge")}</Badge>
                        <span className="truncate text-sm font-medium text-ink">{sensitiveDetailsLocked ? i18n.t("importPage.pendingBillReceived") : item.subject || item.filename}</span>
                      </div>
                      <div className="mt-1 truncate text-xs text-stone">{sensitiveDetailsLocked ? `${i18n.t("importPage.pendingLockedDetail")}${item.status === "ready" ? i18n.t("importPage.pendingCandidates", { count: item.candidateCount }) : ""}` : `${item.sender} · ${item.filename}${item.status === "ready" ? ` · ${i18n.t("importPage.pendingCandidates", { count: item.candidateCount })}` : ""}`}</div>
                      {item.error ? <div className="mt-1 line-clamp-2 text-xs text-destructive">{item.error}</div> : null}
                    </div>
                    <div className="flex shrink-0 gap-2">
                      {actions.retry ? <Button variant="outline" size="sm" onClick={() => void retryPendingImport(item)} disabled={gmailLoading}><RefreshCw className="h-4 w-4" />{sensitiveDetailsLocked ? i18n.t("importPage.unlockRetry") : i18n.t("importPage.retry")}</Button> : null}
                      {actions.dismiss ? <Button variant="outline" size="sm" onClick={() => void dismissPendingImport(item)} disabled={gmailLoading}><Trash2 className="h-4 w-4" />{i18n.t("importPage.dismiss")}</Button> : null}
                      {actions.review ? <Button size="sm" onClick={() => void openPendingImport(item)} disabled={gmailLoading}>{sensitiveDetailsLocked ? i18n.t("importPage.unlockReview") : i18n.t("importPage.review")}<ArrowRight className="h-4 w-4" /></Button> : null}
                    </div>
                  </div>
                );
              })}
            </div>
          ) : gmailStatus?.connected ? <div className="border-t border-line px-4 py-3 text-sm text-stone sm:px-5">{i18n.t("importPage.noPendingGmail")}</div> : null}
      </section>

      <section data-import-workbench="true" className="grid min-w-0 border-b border-line lg:grid-cols-[minmax(280px,0.82fr)_minmax(0,1.18fr)]">
          <div className="min-w-0 border-x border-line lg:border-x-0 lg:border-r">
            <div className="border-b border-line px-4 py-3 sm:px-5">
              <div className="text-sm font-semibold text-ink">{i18n.t("importPage.chooseBillFile")}</div>
              <div className="mt-1 text-xs leading-5 text-stone">{i18n.t("importPage.chooseBillFileDesc")}</div>
            </div>
            <div
              role="button"
              tabIndex={0}
              className={cn(
                "group m-4 flex min-h-44 min-w-0 cursor-pointer flex-col items-center justify-center rounded-md border border-dashed border-line bg-paper/70 p-4 text-center outline-none transition focus-visible:ring-2 focus-visible:ring-[var(--focus-ring)] sm:min-h-52 sm:p-5 lg:min-h-[19rem]",
                dragActive ? "border-brand bg-[var(--selected-bg)]" : "hover:border-brand/60 hover:bg-tag/45",
              )}
              onClick={() => inputRef.current?.click()}
              onKeyDown={(event) => {
                if (event.key === "Enter" || event.key === " ") inputRef.current?.click();
              }}
              onDragEnter={(event) => {
                event.preventDefault();
                setDragActive(true);
              }}
              onDragOver={(event) => event.preventDefault()}
              onDragLeave={() => setDragActive(false)}
              onDrop={(event) => {
                event.preventDefault();
                setDragActive(false);
                resetForFile(event.dataTransfer.files?.[0] ?? null);
              }}
            >
              <input ref={inputRef} type="file" className="hidden" accept=".csv,.tsv,.txt,.xlsx,.xls,.pdf,.eml,.html,.htm,.ofx,.qfx,.qbo,.qif,.xml,.sta,.mt940,.940,.zip" onChange={(event) => resetForFile(event.target.files?.[0] ?? null)} />
              <UploadCloud className="h-9 w-9 text-brand transition group-hover:-translate-y-0.5" />
              <div className="mt-4 text-base font-medium leading-6 text-ink">{i18n.t("importPage.dropOrClick")}</div>
              <div className="mt-1 max-w-full break-words text-sm text-stone">{i18n.t("importPage.currentMode", { label: providerChoiceLabel(selectedProvider), accept: providerChoiceAccept(selectedProvider) })}</div>
              <div className="mt-1 text-xs leading-5 text-stone">{i18n.t("importPage.zipHint")}</div>
              {file ? (
                <div className="mt-5 flex w-full max-w-md items-center gap-3 border-t border-line pt-3 text-left text-sm">
                  <FileSpreadsheet className="h-5 w-5 shrink-0 text-brand" />
                  <div className="min-w-0 flex-1">
                    <div className="line-clamp-2 break-all font-medium leading-5 text-warm">{file.name}</div>
                    <div className="mt-0.5 text-xs text-stone">{fileSize(file.size)}</div>
                  </div>
                </div>
              ) : null}
            </div>
            {takesPassword ? (
              <Label className="block w-full border-t border-line px-4 py-4 text-left sm:px-5">
                <span className="mb-2 block text-sm font-medium text-ink">{i18n.t("importPage.zipPassword")}</span>
                <Input
                  type="password"
                  value={archivePassword}
                  maxLength={256}
                  autoComplete="off"
                  placeholder={i18n.t("importPage.zipPasswordPlaceholder")}
                  className="h-10 bg-panel"
                  onChange={(event) => setArchivePassword(event.target.value)}
                />
                <span className="mt-1 block text-xs leading-5 text-stone">{i18n.t("importPage.zipPasswordHint")}</span>
              </Label>
            ) : null}
          </div>

          <div className="min-w-0 max-w-full overflow-hidden border-x border-line lg:border-x-0">
            <div className="grid min-w-0 xl:grid-cols-[minmax(0,1fr)_minmax(260px,320px)]">
              <div className="min-w-0 max-w-full overflow-hidden border-b border-line xl:border-r">
                <button type="button" className="flex w-full min-w-0 items-center justify-between gap-3 px-4 py-3 text-left" onClick={() => setProviderOpen((value) => !value)}>
                  <span className="min-w-0 flex-1 overflow-hidden">
                    <span className="block truncate font-medium text-ink">{preview ? i18n.t("importPage.previewSource") : i18n.t("importPage.sourceSettings")}：{preview ? providerLabel(preview.provider, providerChoices) : providerChoiceLabel(selectedProvider)}</span>
                    <span className="mt-1 block truncate text-xs text-stone">{isRestoredDraft ? i18n.t("importPage.draftRestoredHint") : providerChoiceDetail(selectedProvider)}</span>
                  </span>
                  {providerOpen ? <ChevronUp className="h-4 w-4 shrink-0 text-stone" /> : <ChevronDown className="h-4 w-4 shrink-0 text-stone" />}
                </button>
                {providerOpen && isRestoredDraft ? (
                  <div className="border-t border-line p-3 text-xs leading-5 text-stone">
                    {i18n.t("importPage.draftRestoredDetail", { provider: preview ? providerLabel(preview.provider, providerChoices) : providerChoiceLabel(selectedProvider) })}
                  </div>
                ) : providerOpen ? (
                  <div className="divide-y divide-line border-t border-line">
                    {providerChoices.map((choice) => (
                      <button
                        key={choice.value}
                        type="button"
                        className={cn(
                          "min-w-0 px-4 py-3 text-left transition",
                          providerOverride === choice.value ? "bg-[var(--selected-bg)] text-ink" : "bg-panel text-olive hover:bg-paper",
                        )}
                        onClick={() => {
                          setProviderOverride(choice.value);
                          setProviderOpen(false);
                        }}
                      >
                        <div className="flex items-center justify-between gap-2">
                          <span className="font-medium">{providerChoiceLabel(choice)}</span>
                          {providerOverride === choice.value ? <Check className="h-4 w-4 text-brand" /> : null}
                        </div>
                        <div className="mt-1 break-words text-xs leading-5 text-stone">{providerChoiceDetail(choice)}</div>
                      </button>
                    ))}
                  </div>
                ) : null}
              </div>

              <div className="min-w-0 max-w-full overflow-hidden border-b border-line bg-panel p-4">
                <div className="mb-3 flex min-w-0 items-center justify-between gap-3 text-xs text-stone">
                  <div className="min-w-0">
                    <div className="truncate text-sm font-medium text-ink">
                      {importStage === "done" ? i18n.t("importPage.importDone") : importStage === "review" ? i18n.t("importPage.previewGenerated") : importStage === "ready" ? i18n.t("importPage.fileReady") : i18n.t("importPage.waitingFile")}
                    </div>
                    <div className="mt-1 flex min-w-0 flex-wrap items-center gap-1.5">
                      <span className={cn("rounded-full px-2 py-0.5", Boolean(file) || Boolean(preview) ? "bg-[var(--selected-bg)] text-brand" : "bg-tag text-stone")}>{i18n.t("importPage.selectStep")}</span>
                      <span className={cn("rounded-full px-2 py-0.5", preview ? "bg-[var(--selected-bg)] text-brand" : "bg-tag text-stone")}>{i18n.t("importPage.previewStep")}</span>
                      <span className={cn("rounded-full px-2 py-0.5", hasCommitted ? "bg-[var(--selected-bg)] text-brand" : "bg-tag text-stone")}>{i18n.t("importPage.writeStep")}</span>
                    </div>
                  </div>
                  {draftSavedAt && !hasCommitted ? <span className="shrink-0">{i18n.t("importPage.draftLabel", { time: formatDraftSavedAt(draftSavedAt) })}</span> : null}
                </div>
                {renderPrimaryActions()}
              </div>
            </div>

            <LastImportByProviderPanel
              latestByProvider={latestImportsByProvider}
              loading={documentsLoading}
              providerChoices={providerChoices}
              onRefresh={() => void loadImportDocuments(true)}
            />

            <div className="min-w-0 max-w-full overflow-hidden bg-panel">
              <button type="button" className="flex w-full min-w-0 items-center justify-between gap-3 px-4 py-3 text-left" onClick={() => setAdvancedOpen((value) => !value)}>
                <span className="min-w-0 flex-1 overflow-hidden">
                  <span className="block text-sm font-medium text-ink">{i18n.t("importPage.advancedOptions")}</span>
                  <span className="mt-1 block truncate text-xs text-stone">{i18n.t("importPage.advancedOptionsHint")}</span>
                </span>
                {advancedOpen ? <ChevronUp className="h-4 w-4 text-stone" /> : <ChevronDown className="h-4 w-4 text-stone" />}
              </button>
              {advancedOpen ? (
                <div className="space-y-4 border-t border-line px-4 py-4">
                  <Label className="block">
                    <span className="mb-2 block">{i18n.t("importPage.sourceOverride")}</span>
                    <Select value={providerOverride} onValueChange={(value) => setProviderOverride(value as ProviderOverride)}>
                      <SelectTrigger className="h-10 w-full min-w-0 bg-panel text-sm text-ink">
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {providerChoices.map((choice) => <SelectItem key={choice.value} value={choice.value}>{providerChoiceLabel(choice)}</SelectItem>)}
                      </SelectContent>
                    </Select>
                  </Label>
                  <div className="flex items-start gap-3 border-t border-line pt-4 text-sm">
                    <Checkbox id="alipay-fund-rounding" className="mt-1" checked={alipayFundRounding} onCheckedChange={(value) => setAlipayFundRounding(value === true)} />
                    <label htmlFor="alipay-fund-rounding" className="cursor-pointer">
                      <span className="font-medium text-warm">{i18n.t("importPage.fundRounding")}</span>
                      <span className="mt-1 block text-xs leading-5 text-stone">{i18n.t("importPage.fundRoundingHint")}</span>
                    </label>
                  </div>
                </div>
              ) : null}
            </div>
          </div>
      </section>

      {preview ? (
        <section data-import-preview-summary="true" className="flex min-w-0 flex-col gap-4 border-x border-b border-line bg-panel px-4 py-4 sm:px-5 md:border-x-0 lg:flex-row lg:items-center lg:justify-between">
            <div className="min-w-0">
              <div className="flex flex-wrap items-center gap-2">
                <Badge variant="outline" className={hasCommitted ? "border-brand/30 bg-[var(--selected-bg)] text-brand" : undefined}>{hasCommitted ? i18n.t("importPage.writtenBadge") : i18n.t("importPage.pendingReviewBadgeShort")}</Badge>
                {activePendingId ? <Badge variant="secondary">{i18n.t("importPage.gmailAutoBadge")}</Badge> : isRestoredDraft ? <Badge variant="secondary">{i18n.t("importPage.restoredDraftBadge")}</Badge> : null}
                <Badge variant="secondary">{providerLabel(preview.provider, providerChoices)}</Badge>
                <span className="text-sm text-stone">{i18n.t("importPage.txCount", { count: entries.length })}</span>
              </div>
              <div className="mt-2 line-clamp-2 break-all font-medium text-ink">{preview.originalFilename}</div>
              <div className="mt-1 text-sm text-stone">
                {i18n.t("importPage.dateRange", { start: preview.dateStart ?? "?", end: preview.dateEnd ?? "?" })}
                {draftSavedAt && !hasCommitted ? <span>{i18n.t("importPage.draftSavedAt", { time: formatDraftSavedAt(draftSavedAt) })}</span> : null}
              </div>
            </div>
            <div className="grid min-w-0 grid-cols-2 gap-2 sm:flex sm:justify-end">
              {hasCommitted ? (
                <Button variant="outline" onClick={clearImportState}>
                  <FileUp className="h-4 w-4" />
                  {i18n.t("importPage.importNewBill")}
                </Button>
              ) : (
                <Button variant="outline" className="border-line text-stone hover:text-destructive" onClick={() => setDiscardDialogOpen(true)} disabled={committing}>
                  <Trash2 className="h-4 w-4" />
                  {i18n.t("importPage.discardDraft")}
                </Button>
              )}
              <Button onClick={() => hasCommitted ? setSuccessDialogOpen(true) : setReviewOpen(true)} variant={hasCommitted ? "secondary" : "default"}>
                {hasCommitted ? <CheckCircle className="h-4 w-4" /> : <ShieldCheck className="h-4 w-4" />}
                {hasCommitted ? i18n.t("importPage.viewResultShort") : i18n.t("importPage.continueReview")}
              </Button>
            </div>
        </section>
      ) : null}

      {preview ? (
        <MobileSheet
          open={reviewOpen}
          title={(
            <>
              <span className="sm:hidden">{i18n.t("importPage.reviewTitle")}</span>
              <span className="hidden sm:inline">{i18n.t("importPage.reviewTitleWithProvider", { provider: providerLabel(preview.provider, providerChoices) })}</span>
            </>
          )}
          onClose={() => setReviewOpen(false)}
          shouldClose={() => !committing}
          size="xl"
          align="center"
          bodyClassName="!p-0 xl:!overflow-hidden"
          panelClassName="!h-[100dvh] !max-h-[100dvh] !rounded-none sm:!h-[92dvh] sm:!max-h-[calc(100dvh-env(safe-area-inset-top)-0.75rem)] sm:!rounded-3xl xl:!h-[96dvh] xl:!max-h-[96dvh] xl:!max-w-[98vw] 2xl:!max-w-[1720px]"
          closeLabel={committing ? i18n.t("importPage.writing") : i18n.t("importPage.close")}
          footer={
            <div>
              <div className="grid min-w-0 gap-2 sm:hidden">
                <div className="flex min-w-0 flex-wrap items-center gap-2 text-xs leading-5 text-stone">
                  <Badge variant={hasCommitted ? "secondary" : "outline"} className={hasCommitted ? "border-brand/30 bg-[var(--selected-bg)] text-brand" : undefined}>
                    {hasCommitted ? i18n.t("importPage.writtenCount", { count: commitResult?.count ?? 0 }) : i18n.t("importPage.pendingWriteCount", { count: entries.length })}
                  </Badge>
                  {!hasCommitted && invalidEntryCount > 0 ? <span className="text-[var(--warning)]">{i18n.t("importPage.needFixCount", { count: invalidEntryCount })}</span> : null}
                  <span className="tabular-nums">{reviewTotalAmount}</span>
                </div>
                <div className="grid min-w-0 grid-cols-[minmax(0,1fr)_minmax(0,1.25fr)] gap-2">
                  <Button className="min-w-0" variant="outline" onClick={() => setReviewOpen(false)} disabled={committing}>{hasCommitted ? i18n.t("importPage.close") : i18n.t("importPage.later")}</Button>
                  <Button className="min-w-0" onClick={commitImport} disabled={!canCommit}>
                    {committing ? <Loader2 className="h-4 w-4 animate-spin" /> : hasCommitted ? <CheckCircle className="h-4 w-4" /> : <ShieldCheck className="h-4 w-4" />}
                    {committing ? i18n.t("importPage.writing") : hasCommitted ? i18n.t("importPage.writtenBadge") : i18n.t("importPage.confirmWrite")}
                  </Button>
                </div>
                {!hasCommitted ? (
                  <Button className="h-8 min-w-0 justify-start px-0 text-xs text-stone hover:text-destructive" variant="ghost" onClick={() => setDiscardDialogOpen(true)} disabled={committing}>
                    <Trash2 className="h-3.5 w-3.5" /> {i18n.t("importPage.discardDraft")}
                  </Button>
                ) : null}
              </div>
              <div className="hidden min-w-0 flex-col gap-3 sm:flex sm:flex-row sm:items-center sm:justify-between">
                <div className="flex min-w-0 flex-wrap items-center gap-2 text-xs leading-5 text-stone">
                <Badge variant={hasCommitted ? "secondary" : "outline"} className={hasCommitted ? "border-brand/30 bg-[var(--selected-bg)] text-brand" : undefined}>
                  {hasCommitted ? i18n.t("importPage.writtenCount", { count: commitResult?.count ?? 0 }) : i18n.t("importPage.pendingWriteCount", { count: entries.length })}
                </Badge>
                {!hasCommitted && invalidEntryCount > 0 ? <span className="text-[var(--warning)]">{i18n.t("importPage.needFixCount", { count: invalidEntryCount })}</span> : null}
                <span>{removedEntryCount > 0 ? i18n.t("importPage.removedCount", { count: removedEntryCount }) : i18n.t("importPage.notRemoved")}</span>
                <span className="tabular-nums">{i18n.t("importPage.totalAmount", { amount: reviewTotalAmount })}</span>
                </div>
                <div className="grid w-full min-w-0 grid-cols-1 gap-2 sm:w-auto sm:grid-cols-[auto_auto_auto]">
                  <Button className="min-w-0 sm:min-w-28" variant="outline" onClick={() => setReviewOpen(false)} disabled={committing}>{hasCommitted ? i18n.t("importPage.close") : i18n.t("importPage.laterHandle")}</Button>
                  {hasCommitted ? (
                    <Button className="min-w-0 sm:min-w-32" variant="secondary" onClick={clearImportState}>
                      <FileUp className="h-4 w-4" />
                      {i18n.t("importPage.importNewBill")}
                    </Button>
                  ) : (
                    <Button className="min-w-0 border-line text-stone hover:text-destructive sm:min-w-28" variant="outline" onClick={() => setDiscardDialogOpen(true)} disabled={committing}>
                      <Trash2 className="h-4 w-4" />
                      {i18n.t("importPage.discardDraft")}
                    </Button>
                  )}
                  <Button className="min-w-0 sm:min-w-36" onClick={commitImport} disabled={!canCommit}>
                    {committing ? <Loader2 className="h-4 w-4 animate-spin" /> : hasCommitted ? <CheckCircle className="h-4 w-4" /> : <ShieldCheck className="h-4 w-4" />}
                    {committing ? i18n.t("importPage.writingEllipsis") : hasCommitted ? i18n.t("importPage.writtenBadge") : i18n.t("importPage.confirmWriteLedger")}
                  </Button>
                </div>
              </div>
            </div>
          }
        >
          <div className="flex h-full min-h-0 min-w-0 flex-col bg-paper">
            <div className="shrink-0 border-b border-line bg-panel px-3 py-2 sm:px-5 sm:py-4 xl:py-3">
              <div className="grid min-w-0 gap-3 lg:grid-cols-[minmax(0,1fr)_auto] lg:items-center">
                <div className="min-w-0">
                  <div className="flex min-w-0 flex-wrap items-center gap-2">
                    <Badge variant="outline">{confidenceLabel(preview.providerDetection.confidence)}</Badge>
                    <Badge variant="secondary">{providerLabel(preview.provider, providerChoices)}</Badge>
                    <span className="min-w-0 break-all text-sm font-medium leading-5 text-ink">{preview.originalFilename}</span>
                  </div>
                  <div className="mt-1 hidden text-xs leading-5 text-stone sm:block">{preview.providerDetection.reason}</div>
                </div>
                <div className="hidden grid-cols-[auto_auto] items-center gap-3 border-l border-line pl-3 text-sm text-stone sm:grid">
                  <span>{preview.dateStart ?? "?"} ~ {preview.dateEnd ?? "?"}</span>
                  <span className="rounded-lg bg-[var(--selected-bg)] px-2 py-1 font-medium text-brand">{i18n.t("importPage.pendingWriteChip", { count: entries.length })}</span>
                </div>
              </div>
              <div className="mt-4 hidden min-w-0 grid-cols-2 gap-px overflow-hidden border border-line bg-line sm:grid sm:grid-cols-4 xl:mt-3">
                <ReviewMetric label={i18n.t("importPage.rawRecords")} value={preview.rawRowCount || preview.candidateCount} detail={i18n.t("importPage.rawRecordsDetail", { count: preview.filteredRowCount || preview.generatedCount })} />
                <ReviewMetric label={i18n.t("importPage.dedupSkipped")} value={preview.skippedDuplicateCount} detail={i18n.t("importPage.dedupSkippedDetail")} />
                <ReviewMetric label={i18n.t("importPage.removed")} value={removedEntryCount} detail={i18n.t("importPage.removedDetail")} tone={removedEntryCount > 0 ? "warn" : "muted"} />
                <ReviewMetric label={i18n.t("importPage.pendingTotal")} value={reviewTotalAmount} detail={i18n.t("importPage.pendingTotalDetail", { count: entries.length })} tone="brand" />
              </div>
            </div>

            <div className="flex min-w-0 flex-1 flex-col gap-2 overflow-y-auto px-2 py-2 sm:gap-3 sm:px-5 sm:py-3 xl:min-h-0 xl:overflow-hidden xl:py-3">
              {preview.warnings.length > 0 ? (
                <Alert className="grid-cols-1 space-y-2 xl:max-h-24 xl:overflow-y-auto xl:pr-3">
                  {preview.warnings.map((warning) => (
                    <div key={warning} className="flex min-w-0 items-start gap-2">
                      <AlertTriangle className="mt-1 h-4 w-4 shrink-0 text-[var(--warning)]" />
                      <span className="min-w-0 break-words leading-6">{warning}</span>
                    </div>
                  ))}
                </Alert>
              ) : null}

              <ImportPostDateMatchPanel
                fills={postDateFills}
                excludedFillIds={excludedFillIds}
                hintedEntries={hintedEntries}
                activeEntryIds={activeEntryIds}
                disabled={committing || hasCommitted}
                onToggleFill={togglePostDateFill}
                onRemoveEntry={removeEntry}
                onRestoreEntry={restoreEntry}
              />

              {!hasCommitted && entries.length > 0 ? (
                <div className="flex min-w-0 flex-col gap-2 border border-line bg-panel p-3 sm:flex-row sm:items-center">
                  <div className="flex shrink-0 items-center gap-2">
                    <Checkbox
                      id="import-select-all-tags"
                      className="relative after:absolute after:-inset-3"
                      checked={allEntriesSelectedForTags ? true : selectedTagEntryCount > 0 ? "indeterminate" : false}
                      onCheckedChange={(checked) => toggleAllTagEntries(checked === true)}
                      disabled={committing}
                    />
                    <Label htmlFor="import-select-all-tags" className="cursor-pointer text-sm text-ink">
                      {i18n.t("importPage.selectedForTags", { count: selectedTagEntryCount })}
                    </Label>
                  </div>
                  <div className="grid min-w-0 flex-1 grid-cols-2 items-center gap-2 sm:ml-2 sm:flex">
                    <div className="relative col-span-2 min-w-0 flex-1">
                      <Tag className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-stone" />
                      <Input
                        className="h-11 min-w-0 bg-paper pl-9 sm:h-9"
                        value={bulkTagInput}
                        onChange={(event) => setBulkTagInput(event.target.value)}
                        placeholder={i18n.t("importPage.bulkTagPlaceholder")}
                        aria-label={i18n.t("importPage.bulkTagPlaceholder")}
                        maxLength={1024}
                        disabled={committing}
                        onKeyDown={(event) => {
                          if (event.key === "Enter") applyBulkImportTags("add");
                        }}
                      />
                    </div>
                    <Button type="button" size="sm" className="h-11 sm:h-9" onClick={() => applyBulkImportTags("add")} disabled={committing || selectedTagEntryCount === 0}>{i18n.t("importPage.addTags")}</Button>
                    <Button type="button" size="sm" variant="outline" className="h-11 sm:h-9" onClick={() => applyBulkImportTags("remove")} disabled={committing || selectedTagEntryCount === 0}>{i18n.t("importPage.removeTags")}</Button>
                  </div>
                </div>
              ) : null}

              <div className="grid min-w-0 gap-px border border-line bg-line xl:min-h-0 xl:flex-1 xl:grid-cols-[minmax(320px,0.72fr)_minmax(560px,1.28fr)] xl:items-stretch xl:overflow-hidden 2xl:grid-cols-[minmax(360px,0.7fr)_minmax(680px,1.3fr)]">
                <section className="hidden min-w-0 overflow-hidden bg-panel xl:order-1 xl:flex xl:min-h-0 xl:flex-col">
                  <div className="flex min-w-0 flex-col gap-2 border-b border-line bg-paper px-3 py-3 sm:flex-row sm:items-center sm:justify-between">
                    <div className="min-w-0">
                      <div className="text-sm font-medium text-ink">{i18n.t("importPage.candidateTransactions")}</div>
                      <div className="mt-0.5 text-xs text-stone">{entries.length === 0 ? i18n.t("importPage.candidateEmptyHint") : i18n.t("importPage.candidateReviewHint")}</div>
                    </div>
                    <div className="flex min-w-0 flex-wrap items-center gap-2 text-xs text-stone">
                      <span className="rounded-full bg-tag px-2 py-1">{i18n.t("importPage.pendingWriteChip", { count: entries.length })}</span>
                      <span className="rounded-full bg-tag px-2 py-1">{i18n.t("importPage.removedChip", { count: removedEntryCount })}</span>
                    </div>
                  </div>
                  {entries.length === 0 ? (
                    <div className="px-4 py-10 text-center text-sm text-stone">{i18n.t("importPage.noPendingTransactions")}</div>
                  ) : (
                    <div className="divide-y divide-line xl:min-h-0 xl:flex-1 xl:overflow-y-auto">
                      {entries.map((entry, index) => {
                        const selected = selectedEntry?.id === entry.id;
                        return (
                          <article
                            key={entry.id}
                            className={cn(
                              "relative grid min-w-0 grid-cols-[2.75rem_minmax(0,1fr)_2.75rem] items-center transition",
                              selected ? "bg-[var(--selected-bg)]" : "bg-panel hover:bg-paper",
                            )}
                          >
                            {selected ? <span className="absolute inset-y-2 left-0 w-1 rounded-r-full bg-brand" aria-hidden="true" /> : null}
                            <div className="grid h-11 place-items-center">
                              <Checkbox
                                checked={selectedTagEntryIds.has(entry.id)}
                                className="relative after:absolute after:-inset-3"
                                onCheckedChange={(checked) => toggleTagEntry(entry.id, checked === true)}
                                aria-label={i18n.t("importPage.selectTransactionForTags", { payee: entry.payee || entry.narration })}
                                disabled={committing || hasCommitted}
                              />
                            </div>
                            <button type="button" className="min-w-0 px-3 py-2.5 pl-4 text-left" onClick={() => selectReviewEntry(entry.id)}>
                              <div className="grid min-w-0 gap-2 md:grid-cols-[5rem_minmax(0,1fr)_8rem] md:items-center">
                                <div className="flex min-w-0 items-center gap-2 md:block">
                                  <span className="font-mono text-[11px] text-stone">{String(index + 1).padStart(2, "0")}</span>
                                  <span className={cn("inline-flex rounded-full px-2 py-0.5 text-xs font-medium", selected ? "bg-brand text-paper" : "bg-tag text-warm")}>{entry.date}</span>
                                </div>
                                <div className="min-w-0">
                                  <div className="flex min-w-0 items-center gap-2">
                                    <span className="min-w-0 truncate text-sm font-medium text-ink">{entry.payee || i18n.t("importPage.unnamedMerchant")}</span>
                                    {entry.source ? <span className="shrink-0 rounded-full border border-brand/35 px-1.5 py-0.5 text-xs text-brand">{entry.source}</span> : null}
                                  </div>
                                  <div className="mt-0.5 truncate text-xs text-stone">{entry.narration || i18n.t("importPage.noTitle")}</div>
                                  {entry.duplicateHint ? <div className="mt-1 truncate text-xs text-[var(--warning)]">{duplicateHintLabel(entry.duplicateHint)}</div> : null}
                                  {(entry.tags?.length ?? 0) > 0 ? <div className="mt-1 flex min-w-0 flex-wrap gap-1">{entry.tags?.map((tag) => <span key={tag} className="rounded-full bg-tag px-1.5 py-0.5 text-xs text-olive">#{tag}</span>)}</div> : null}
                                </div>
                                <div className="text-left md:text-right">
                                  <div className="font-serif text-lg font-medium leading-none text-warm tabular-nums">{formatMoney(entry.amount, entry.currency)}</div>
                                  <div className="mt-1 truncate text-[11px] text-stone">{accountDisplayName(importFlowForEntry(entry).to)}</div>
                                </div>
                              </div>
                            </button>
                            <Button
                              type="button"
                              variant="ghost"
                              size="icon"
                              className="mr-1 h-9 w-9 shrink-0 text-stone hover:text-destructive"
                              onClick={() => removeEntry(entry.id)}
                              disabled={committing || hasCommitted}
                              title={i18n.t("importPage.removeCandidate")}
                            >
                              <Trash2 className="h-4 w-4" />
                            </Button>
                          </article>
                        );
                      })}
                    </div>
                  )}
                </section>

                {selectedEntry ? (
                  <aside ref={reviewDetailRef} className="order-1 min-w-0 scroll-mt-3 overflow-hidden bg-panel xl:order-2 xl:min-h-0 xl:overflow-y-auto">
                    <div className="border-b border-line bg-paper px-4 py-3">
                      <div className="flex min-w-0 items-center justify-between gap-3">
                        <div className="min-w-0">
                          <div className="text-[11px] uppercase tracking-[0.12em] text-stone">{i18n.t("importPage.editing")}</div>
                          <div className="mt-1 text-lg font-medium leading-7 text-ink">{selectedEntryIndex + 1}/{entries.length}</div>
                        </div>
                        <div className="flex shrink-0 items-center gap-1">
                          <Button type="button" variant="outline" size="icon-sm" onClick={() => selectEntryOffset(-1)} disabled={entries.length <= 1} title={i18n.t("importPage.previous")}>
                            <ChevronUp className="h-4 w-4" />
                          </Button>
                          <Button type="button" variant="outline" size="icon-sm" onClick={() => selectEntryOffset(1)} disabled={entries.length <= 1} title={i18n.t("importPage.next")}>
                            <ChevronDown className="h-4 w-4" />
                          </Button>
                        </div>
                      </div>
                    </div>

                    <div className="space-y-4 p-4">
                      <ImportEntryEditor
                        entry={selectedEntry}
                        fromLabel={accountDisplayName(importFlowForEntry(selectedEntry).from)}
                        toLabel={accountDisplayName(importFlowForEntry(selectedEntry).to)}
                        accountOptions={postingAccountOptions(selectedEntry)}
                        disabled={committing || hasCommitted}
                        onEntryChange={(patch) => updateEntry(selectedEntry.id, patch)}
                        onPostingChange={(index, patch) => updatePosting(selectedEntry.id, index, patch)}
                        onPostingAdd={() => addPosting(selectedEntry.id)}
                        onPostingRemove={(index) => removePosting(selectedEntry.id, index)}
                      />

                      <details open className="border-t border-line pt-3">
                        <summary className="cursor-pointer text-xs font-medium text-olive"><Pencil className="mr-1 inline h-3 w-3" />{i18n.t("importPage.noteMetadata")}</summary>
                        <div className="mt-3 grid gap-2">
                          <Label className="block">
                            <span className="mb-1.5 block text-xs text-stone">note</span>
                            <Input className="h-10 border-line bg-panel" value={selectedEntry.metadata.note ?? ""} onChange={(event) => updateMetadata(selectedEntry.id, "note", event.target.value)} placeholder={i18n.t("importPage.notePlaceholder")} disabled={committing || hasCommitted} />
                          </Label>
                          <Label className="block">
                            <span className="mb-1.5 block text-xs text-stone">purpose</span>
                            <Input className="h-10 border-line bg-panel" value={selectedEntry.metadata.purpose ?? ""} onChange={(event) => updateMetadata(selectedEntry.id, "purpose", event.target.value)} placeholder={i18n.t("importPage.purposePlaceholder")} disabled={committing || hasCommitted} />
                          </Label>
                        </div>
                      </details>

                      <Button
                        type="button"
                        variant="outline"
                        className="w-full border-line bg-panel text-stone hover:text-destructive"
                        onClick={() => removeEntry(selectedEntry.id)}
                        disabled={committing || hasCommitted}
                      >
                        <Trash2 className="h-4 w-4" />
                        {i18n.t("importPage.removeCurrent")}
                      </Button>
                    </div>
                  </aside>
                ) : null}

                {entries.length > 0 ? (
                  <details className="order-2 min-w-0 overflow-hidden border border-line bg-panel xl:hidden">
                    <summary className="flex cursor-pointer list-none items-center justify-between gap-3 bg-paper px-3 py-3 text-sm font-medium text-ink [&::-webkit-details-marker]:hidden">
                      <span>{i18n.t("importPage.candidateTransactions")}</span>
                      <span className="rounded-full bg-tag px-2 py-1 text-xs font-normal text-stone">{i18n.t("importPage.pendingWriteChip", { count: entries.length })}</span>
                    </summary>
                    <div className="max-h-80 divide-y divide-line overflow-y-auto border-t border-line">
                      {entries.map((entry, index) => {
                        const selected = selectedEntry?.id === entry.id;
                        return (
                          <article key={entry.id} className={cn("grid min-w-0 grid-cols-[2.5rem_minmax(0,1fr)_2.5rem] items-center", selected ? "bg-[var(--selected-bg)]" : "bg-panel")}>
                            <div className="grid h-11 place-items-center">
                              <Checkbox
                                checked={selectedTagEntryIds.has(entry.id)}
                                className="relative after:absolute after:-inset-3"
                                onCheckedChange={(checked) => toggleTagEntry(entry.id, checked === true)}
                                aria-label={i18n.t("importPage.selectTransactionForTags", { payee: entry.payee || entry.narration })}
                                disabled={committing || hasCommitted}
                              />
                            </div>
                            <button type="button" className="min-w-0 px-3 py-2 text-left" onClick={() => selectReviewEntry(entry.id)}>
                              <div className="flex min-w-0 items-center justify-between gap-3">
                                <div className="min-w-0">
                                  <div className="flex min-w-0 items-center gap-2">
                                    <span className="font-mono text-[11px] text-stone">{String(index + 1).padStart(2, "0")}</span>
                                    <span className="min-w-0 truncate text-sm font-medium text-ink">{entry.payee || i18n.t("importPage.unnamedMerchant")}</span>
                                  </div>
                                  <div className="mt-0.5 truncate text-xs text-stone">{entry.date} · {entry.narration || i18n.t("importPage.noTitle")}</div>
                                  {entry.duplicateHint ? <div className="mt-0.5 truncate text-xs text-[var(--warning)]">{duplicateHintLabel(entry.duplicateHint)}</div> : null}
                                  {(entry.tags?.length ?? 0) > 0 ? <div className="mt-1 truncate text-xs text-olive">{entry.tags?.map((tag) => `#${tag}`).join(" ")}</div> : null}
                                </div>
                                <div className="shrink-0 text-right font-serif text-sm font-medium text-warm tabular-nums">{formatMoney(entry.amount, entry.currency)}</div>
                              </div>
                            </button>
                            <Button type="button" variant="ghost" size="icon-sm" className="mr-1 text-stone hover:text-destructive" onClick={() => removeEntry(entry.id)} disabled={committing || hasCommitted} title={i18n.t("importPage.removeCandidate")}>
                              <Trash2 className="h-4 w-4" />
                            </Button>
                          </article>
                        );
                      })}
                    </div>
                  </details>
                ) : null}
              </div>

              <div className="shrink-0 overflow-hidden border border-line bg-panel">
                <Button variant="ghost" className="flex h-11 w-full justify-start rounded-none px-3 text-stone" onClick={() => setRawOpen((value) => !value)}>
                  {rawOpen ? <ChevronUp className="h-4 w-4" /> : <ChevronDown className="h-4 w-4" />}
                  {i18n.t("importPage.rawOutput")}
                </Button>
                {rawOpen ? (
                  <div className="grid gap-3 border-t border-line p-3 lg:grid-cols-2">
                    <pre className="max-h-96 overflow-auto rounded-xl border border-line bg-ink p-4 text-xs leading-5 text-paper">{preview.dedupReport}</pre>
                    <pre className="max-h-96 overflow-auto rounded-xl border border-line bg-ink p-4 text-xs leading-5 text-paper">{preview.generatedBean}</pre>
                  </div>
                ) : null}
              </div>
            </div>
          </div>
        </MobileSheet>
      ) : null}

      {commitResult?.ok ? (
        <ImportSuccessDialog
          open={successDialogOpen}
          result={commitResult}
          onOpenChange={setSuccessDialogOpen}
          onImportAnother={clearImportState}
        />
      ) : null}

      {importDocuments.some((document) => document.provider === "hsbchk-credit") ? (
        <PostDateBackfillPanel showToast={showToast} onWritten={onImported} />
      ) : null}

      <ImportHistoryPanel documents={importDocuments} loading={documentsLoading} error={documentsError} providerChoices={providerChoices} onRefresh={() => void loadImportDocuments(true)} />

      <AlertDialog open={discardDialogOpen} onOpenChange={setDiscardDialogOpen}>
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>{i18n.t("importPage.discardTitle")}</AlertDialogTitle>
            <AlertDialogDescription>
              {i18n.t("importPage.discardDesc")}
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel>{i18n.t("importPage.continueReviewing")}</AlertDialogCancel>
            <AlertDialogAction className="bg-destructive text-white hover:bg-destructive/90" onClick={clearImportState}>{i18n.t("importPage.confirmDiscard")}</AlertDialogAction>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </div>
  );
}

function LastImportByProviderPanel({
  latestByProvider,
  loading,
  providerChoices,
  onRefresh,
}: {
  latestByProvider: Partial<Record<Provider, ImportDocument>>;
  loading: boolean;
  providerChoices: ProviderChoice[];
  onRefresh: () => void;
}) {
  const providers = providerChoices.filter((choice): choice is ProviderChoice & { value: Provider } => isProvider(choice.value));
  return (
    <section className="min-w-0 max-w-full overflow-hidden border-b border-line bg-panel">
      <div className="flex min-w-0 items-center justify-between gap-3 px-4 py-3">
        <div className="min-w-0">
          <div className="flex min-w-0 items-center gap-2">
            <CalendarClock className="h-4 w-4 shrink-0 text-brand" />
            <div className="truncate text-sm font-medium text-ink">{i18n.t("importPage.billDeadline")}</div>
          </div>
        </div>
        <Button type="button" variant="outline" size="icon-sm" onClick={onRefresh} disabled={loading} title={i18n.t("importPage.refreshImports")}>
          <RefreshCw className={cn("h-4 w-4", loading ? "animate-spin" : "")} />
        </Button>
      </div>

      <div className="grid min-w-0 grid-cols-2 gap-px border-t border-line bg-line sm:grid-cols-3 xl:grid-cols-5">
        {providers.map((provider) => {
          const document = latestByProvider[provider.value];
          return (
            <div key={provider.value} className="min-w-0 bg-panel px-3 py-2.5" title={document ? `${providerChoiceLabel(provider)}: ${formatImportDocumentRange(document)} · ${document.name}` : `${providerChoiceLabel(provider)}: ${i18n.t("importPage.noRecords")}`}>
              <div className="truncate text-xs leading-5 text-stone">{providerChoiceLabel(provider)}</div>
              <div className={cn("mt-0.5 truncate text-sm font-medium tabular-nums", document ? "text-brand" : "text-stone")}>
                {document ? document.dateEnd || document.dateStart || i18n.t("importPage.unknownDate") : i18n.t("importPage.noRecords")}
              </div>
            </div>
          );
        })}
      </div>
    </section>
  );
}

function ImportHistoryPanel({
  documents,
  loading,
  error,
  providerChoices,
  onRefresh,
}: {
  documents: ImportDocument[];
  loading: boolean;
  error: string;
  providerChoices: ProviderChoice[];
  onRefresh: () => void;
}) {
  const totalSize = documents.reduce((sum, document) => sum + document.size, 0);
  return (
    <section data-import-history="true" className="min-w-0 overflow-hidden border-x border-b border-line bg-panel md:border-x-0">
        <div className="flex min-w-0 flex-col gap-3 border-b border-line bg-paper px-4 py-4 sm:flex-row sm:items-center sm:justify-between sm:px-5">
          <div className="min-w-0">
            <div className="flex min-w-0 items-center gap-2">
              <FileArchive className="h-4 w-4 shrink-0 text-brand" />
              <h2 className="truncate text-sm font-medium text-ink">{i18n.t("importPage.historyTitle")}</h2>
            </div>
            <div className="mt-1 text-xs leading-5 text-stone">{documents.length ? i18n.t("importPage.historyCount", { count: documents.length, size: fileSize(totalSize) }) : i18n.t("importPage.historyEmpty")}</div>
          </div>
          <Button type="button" variant="outline" size="sm" onClick={onRefresh} disabled={loading}>
            <RefreshCw className={cn("h-4 w-4", loading ? "animate-spin" : "")} />
            {i18n.t("importPage.refresh")}
          </Button>
        </div>

        {error ? (
          <Alert variant="destructive" className="m-4 flex items-start gap-2 sm:m-5">
            <AlertTriangle className="mt-1 h-4 w-4 shrink-0" />
            <span>{error}</span>
          </Alert>
        ) : documents.length === 0 ? (
          <div className="grid min-h-36 place-items-center px-4 py-8 text-center text-sm text-stone">
            {loading ? i18n.t("importPage.loadingHistory") : i18n.t("importPage.noArchived")}
          </div>
        ) : (
          <div className="divide-y divide-line">
            {documents.map((document) => {
              const href = importDocumentHref(document);
              return (
                <article key={document.path} className="grid min-w-0 gap-3 px-4 py-3 transition hover:bg-paper sm:grid-cols-[minmax(0,1fr)_auto] sm:items-center sm:px-5">
                  <div className="flex min-w-0 items-start gap-3">
                    <FileText className="mt-0.5 h-5 w-5 shrink-0 text-brand" />
                    <div className="min-w-0 flex-1">
                      <div className="flex min-w-0 flex-wrap items-center gap-2">
                        <span className="min-w-0 break-all text-sm font-medium leading-5 text-ink">{document.name}</span>
                        <Badge variant="secondary">{importDocumentTypeLabel(document)}</Badge>
                        {document.provider ? <Badge variant="outline">{providerLabel(document.provider as Provider, providerChoices)}</Badge> : null}
                      </div>
                      <div className="mt-1 flex min-w-0 flex-wrap items-center gap-x-3 gap-y-1 text-xs leading-5 text-stone">
                        <span>{formatImportDocumentRange(document)}</span>
                        <span>{document.year}</span>
                        <span>{fileSize(document.size)}</span>
                        <span>{formatImportDocumentTime(document.modTime)}</span>
                      </div>
                      <div className="mt-1 break-all font-mono text-[11px] leading-5 text-stone">{document.path}</div>
                    </div>
                  </div>
                  <div className="grid min-w-0 grid-cols-2 gap-2 sm:flex sm:justify-end">
                    <Button asChild variant="outline" size="sm" className="min-w-0">
                      <a href={href} target="_blank" rel="noreferrer">
                        <ExternalLink className="h-4 w-4" />
                        {i18n.t("importPage.open")}
                      </a>
                    </Button>
                    <Button asChild variant="secondary" size="sm" className="min-w-0">
                      <a href={href} download={document.name}>
                        <Download className="h-4 w-4" />
                        {i18n.t("importPage.download")}
                      </a>
                    </Button>
                  </div>
                </article>
              );
            })}
          </div>
        )}
    </section>
  );
}

function importDocumentHref(document: ImportDocument) {
  return activeApiEndpointRequestUrl(`/api/ledger/imports/documents/file?path=${encodeURIComponent(document.path)}`);
}

function importDocumentTypeLabel(document: ImportDocument) {
  const ext = document.ext.replace(".", "").trim();
  return ext ? ext.toUpperCase() : "FILE";
}

function formatImportDocumentRange(document: ImportDocument) {
  if (document.dateStart && document.dateEnd) return `${document.dateStart} ~ ${document.dateEnd}`;
  return i18n.t("importPage.unknownPeriod");
}

function formatImportDocumentTime(value: string) {
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return i18n.t("importPage.unknownTime");
  return date.toLocaleString(i18n.language, { month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit" });
}

export function importFlowForEntry(entry: ImportEntry) {
  const category = entry.categoryAccount;
  const funding = entry.fundingAccount;
  const postings = entry.postings.map((posting) => ({
    account: posting.account.startsWith("Expenses:") || posting.account.startsWith("Income:") ? category : posting.account,
    amount: Number(posting.amount),
  }));
  const outflow = postings.find((posting) => posting.amount < 0);
  const inflow = postings.find((posting) => posting.amount > 0);
  if (outflow && inflow) {
    if (category.startsWith("Income:")) return { from: outflow.account, to: inflow.account, kind: i18n.t("importPage.flowIncome") };
    if (category.startsWith("Expenses:")) return { from: outflow.account, to: inflow.account, kind: outflow.account === category ? i18n.t("importPage.flowRefund") : i18n.t("importPage.flowExpense") };
    return { from: outflow.account, to: inflow.account, kind: i18n.t("importPage.flowTransfer") };
  }
  if (category.startsWith("Income:")) return { from: category, to: funding || category, kind: i18n.t("importPage.flowIncome") };
  if (category.startsWith("Expenses:")) return { from: funding || category, to: category, kind: i18n.t("importPage.flowExpense") };
  return { from: funding || postings[0]?.account || category, to: category || postings[1]?.account || funding, kind: i18n.t("importPage.flowFunds") };
}

function isCategoryPosting(account: string) {
  return account.startsWith("Expenses:") || account.startsWith("Income:");
}

function normalizeImportPostingAccounts(entry: ImportEntry, postings: ImportPosting[]) {
  const accounts = new Set(postings.map((posting) => posting.account).filter(Boolean));
  const categoryAccount = accounts.has(entry.categoryAccount)
    ? entry.categoryAccount
    : postings.find((posting) => isCategoryPosting(posting.account))?.account || postings[0]?.account || entry.categoryAccount;
  const fundingAccount = accounts.has(entry.fundingAccount) && entry.fundingAccount !== categoryAccount
    ? entry.fundingAccount
    : postings.find((posting) => posting.account && posting.account !== categoryAccount && !isCategoryPosting(posting.account))?.account
      || postings.find((posting) => posting.account && posting.account !== categoryAccount)?.account
      || entry.fundingAccount;
  const amountPosting = postings.find((posting) => posting.account === fundingAccount)
    ?? postings.find((posting) => posting.account === categoryAccount)
    ?? postings.find((posting) => Number.isFinite(Number(posting.amount)));
  const amount = amountPosting && Number.isFinite(Number(amountPosting.amount)) ? Math.abs(Number(amountPosting.amount)) : entry.amount;
  return {
    ...entry,
    categoryAccount,
    fundingAccount,
    amount,
    currency: amountPosting?.currency || entry.currency,
    postings,
  };
}

export function updateImportPosting(entry: ImportEntry, index: number, patch: Partial<ImportPosting>) {
  const currentPosting = entry.postings[index];
  if (!currentPosting) return entry;
  const postings = entry.postings.map((posting, postingIndex) => (postingIndex === index ? { ...posting, ...patch } : posting));
  const nextEntry = { ...entry };
  if (patch.account !== undefined) {
    if (currentPosting.account === entry.categoryAccount) nextEntry.categoryAccount = patch.account;
    if (currentPosting.account === entry.fundingAccount) nextEntry.fundingAccount = patch.account;
  }
  return normalizeImportPostingAccounts(nextEntry, postings);
}

export function appendImportPosting(entry: ImportEntry) {
  const currency = entry.postings.at(-1)?.currency || entry.currency || "CNY";
  return normalizeImportPostingAccounts(entry, [...entry.postings, { account: "", amount: "", currency }]);
}

export function removeImportPosting(entry: ImportEntry, index: number) {
  if (entry.postings.length <= 2 || !entry.postings[index]) return entry;
  return normalizeImportPostingAccounts(entry, entry.postings.filter((_, postingIndex) => postingIndex !== index));
}

export function summarizeImportPostings(postings: ImportPosting[]) {
  const totals = new Map<string, number>();
  let hasInvalidAmount = false;
  for (const posting of postings) {
    const amount = Number(posting.amount);
    const currency = posting.currency.trim().toUpperCase() || i18n.t("importPage.none");
    if (!Number.isFinite(amount)) {
      hasInvalidAmount = true;
      continue;
    }
    totals.set(currency, (totals.get(currency) ?? 0) + amount);
  }
  return {
    hasInvalidAmount,
    totals: [...totals.entries()].sort(([left], [right]) => left.localeCompare(right)).map(([currency, amount]) => ({ currency, amount })),
  };
}

export function importEntryHasReviewError(entry: ImportEntry) {
  return (entry.tags ?? []).length > 50 || (entry.tags ?? []).some((tag) => tag.length > 64 || !importTagPattern.test(tag)) || entry.postings.length < 2 || entry.postings.some((posting) => (
    !posting.account.trim()
    || !posting.amount.trim()
    || !Number.isFinite(Number(posting.amount))
    || !posting.currency.trim()
  ));
}

const importTagPattern = /^[A-Za-z0-9_-]+$/;

function normalizeImportTags(tags: string[]) {
  return [...new Set(tags.map((tag) => tag.trim().replace(/^#+/, "")).filter(Boolean))];
}

function ImportEntryEditor({
  entry,
  fromLabel,
  toLabel,
  accountOptions,
  disabled,
  onEntryChange,
  onPostingChange,
  onPostingAdd,
  onPostingRemove,
}: {
  entry: ImportEntry;
  fromLabel: string;
  toLabel: string;
  accountOptions: AccountOption[];
  disabled: boolean;
  onEntryChange: (patch: Partial<ImportEntry>) => void;
  onPostingChange: (index: number, patch: Partial<ImportPosting>) => void;
  onPostingAdd: () => void;
  onPostingRemove: (index: number) => void;
}) {
  const flow = importFlowForEntry(entry);
  const tagSignature = (entry.tags ?? []).join("\u0000");
  const [tagText, setTagText] = useState(() => (entry.tags ?? []).map((tag) => `#${tag}`).join(" "));
  useEffect(() => {
    setTagText((entry.tags ?? []).map((tag) => `#${tag}`).join(" "));
  }, [entry.id, tagSignature]);
  const postingSummary = summarizeImportPostings(entry.postings);
  const metaItems = [
    { label: i18n.t("importPage.methodLabel"), value: entry.method || "-" },
    { label: i18n.t("importPage.orderIdLabel"), value: entry.orderId || "-" },
  ];
  return (
    <div className="min-w-0 divide-y divide-line border-y border-line">
      <section className="bg-[var(--selected-bg)] p-3 sm:p-4">
        <div className="flex min-w-0 flex-col gap-3 sm:flex-row sm:items-start sm:justify-between sm:gap-4">
          <div className="min-w-0">
            <div className="text-xs font-medium text-brand">{flow.kind}</div>
            <div className="mt-1 truncate text-lg font-medium leading-7 text-ink" title={entry.payee || i18n.t("importPage.unnamedMerchant")}>{entry.payee || i18n.t("importPage.unnamedMerchant")}</div>
            <div className="mt-2 flex min-w-0 flex-wrap items-center gap-2">
              <Badge variant="secondary" className="bg-panel text-warm">{entry.date}</Badge>
              <Badge variant="outline" className="border-brand/35 bg-panel text-warm">{i18n.t("importPage.accountsOf", { count: entry.postings.length })}</Badge>
              {entry.source ? <Badge variant="outline" className="border-brand/50 bg-panel text-brand">{entry.source}</Badge> : null}
            </div>
          </div>
          <div className="shrink-0 text-left sm:text-right">
            <div className="font-serif text-2xl font-medium leading-none text-warm tabular-nums">{formatMoney(entry.amount, entry.currency)}</div>
            <div className="mt-1 text-xs text-stone">{i18n.t("importPage.mainAmount")}</div>
          </div>
        </div>
        <div className="mt-3 grid min-w-0 grid-cols-[minmax(0,1fr)_auto_minmax(0,1fr)] items-center gap-2 border-t border-brand/15 pt-3">
          <FlowEndpoint label={i18n.t("importPage.flowFrom")} account={fromLabel} raw={flow.from} />
          <ArrowRight className="h-4 w-4 text-brand" aria-hidden="true" />
          <FlowEndpoint label={i18n.t("importPage.flowTo")} account={toLabel} raw={flow.to} align="right" />
        </div>
      </section>

      <section className="bg-panel p-3 sm:p-4">
        <div className="mb-3">
          <div className="text-sm font-medium text-ink">{i18n.t("importPage.txInfo")}</div>
          <div className="mt-0.5 hidden text-xs text-stone sm:block">{i18n.t("importPage.txInfoHint")}</div>
        </div>
        <div className="grid min-w-0 gap-3 sm:grid-cols-[minmax(9rem,0.7fr)_7rem_minmax(0,1.3fr)]">
          <Label className="block min-w-0">
            <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.dateLabel")}</span>
            <Input type="date" className="h-10 min-w-0 bg-panel" value={entry.date} onChange={(event) => onEntryChange({ date: event.target.value })} disabled={disabled} />
          </Label>
          <Label className="block min-w-0">
            <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.statusLabel")}</span>
            <Select value={entry.flag} onValueChange={(value) => onEntryChange({ flag: value as ImportEntry["flag"] })} disabled={disabled}>
              <SelectTrigger className="h-10 w-full min-w-0 bg-panel"><SelectValue /></SelectTrigger>
              <SelectContent><SelectItem value="*">{i18n.t("importPage.confirmedFlag")}</SelectItem><SelectItem value="!">{i18n.t("importPage.pendingFlag")}</SelectItem></SelectContent>
            </Select>
          </Label>
          <Label className="block min-w-0">
            <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.payeeLabel")}</span>
            <Input className="h-10 min-w-0 bg-panel" value={entry.payee} onChange={(event) => onEntryChange({ payee: event.target.value })} disabled={disabled} />
          </Label>
        </div>
        <Label className="mt-3 block min-w-0">
          <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.narrationLabel")}</span>
          <Input className="h-10 min-w-0 bg-panel" value={entry.narration} onChange={(event) => onEntryChange({ narration: event.target.value })} disabled={disabled} />
        </Label>
        <Label className="mt-3 block min-w-0">
          <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.tagsLabel")}</span>
          <Input
            className="h-10 min-w-0 bg-panel"
            value={tagText}
            onChange={(event) => {
              setTagText(event.target.value);
              onEntryChange({ tags: normalizeImportTags(event.target.value.split(/[\s,]+/)) });
            }}
            disabled={disabled}
            placeholder="#travel #trip-2026-hokkaido"
            maxLength={1024}
            aria-invalid={(entry.tags ?? []).some((tag) => !importTagPattern.test(tag))}
          />
          <span className="mt-1 block text-xs leading-5 text-stone">{i18n.t("importPage.tagsHint")}</span>
        </Label>
      </section>

      <section className="bg-paper/55 p-3 sm:p-4">
        <div className="flex min-w-0 items-start justify-between gap-3">
          <div className="min-w-0">
            <div className="text-sm font-medium text-ink">{i18n.t("importPage.postingsDetail")}</div>
            <div className="mt-0.5 hidden text-xs leading-5 text-stone sm:block">{i18n.t("importPage.postingsDetailHint")}</div>
          </div>
          <Button type="button" variant="outline" className="h-9 shrink-0 bg-panel px-3" onClick={onPostingAdd} disabled={disabled}>
            <Plus className="h-4 w-4" />
            {i18n.t("importPage.addAccount")}
          </Button>
        </div>

        <div className="mt-3 flex min-w-0 flex-wrap items-center gap-2 text-xs">
          {postingSummary.totals.map((total) => {
            const balanced = Math.abs(total.amount) < 0.000001;
            return <span key={total.currency} className={cn("rounded-full border px-2 py-1 tabular-nums", balanced ? "border-brand/30 bg-[var(--selected-bg)] text-brand" : "border-[var(--warning)]/40 bg-[var(--warning)]/10 text-[var(--warning)]")}>{i18n.t("importPage.subtotal", { currency: total.currency, amount: balanced ? "0.00" : total.amount.toFixed(2) })}</span>;
          })}
          {postingSummary.hasInvalidAmount ? <span className="rounded-full bg-destructive/10 px-2 py-1 text-destructive">{i18n.t("importPage.invalidAmount")}</span> : null}
          {entry.postings.some((posting) => posting.priceKind || posting.priceAmount || posting.priceCurrency) ? <span className="text-stone">{i18n.t("importPage.pricedPostingsHint")}</span> : null}
        </div>

        <div className="mt-3 min-w-0 divide-y divide-line border-y border-line">
          {entry.postings.map((posting, index) => {
            const role = posting.account === entry.categoryAccount ? i18n.t("importPage.roleMainCategory") : posting.account === entry.fundingAccount ? i18n.t("importPage.roleFundingAccount") : isCategoryPosting(posting.account) ? i18n.t("importPage.roleSplitCategory") : i18n.t("importPage.roleAccount", { index: index + 1 });
            const hasPrice = Boolean(posting.priceKind || posting.priceAmount || posting.priceCurrency);
            return (
              <div key={`${index}-${posting.account}`} className="min-w-0 bg-panel py-3 first:pt-0 last:pb-0">
                <div className="mb-2 flex min-w-0 items-center justify-between gap-3">
                  <div className="flex min-w-0 items-center gap-2">
                    <span className="grid h-6 w-6 shrink-0 place-items-center rounded-full bg-tag font-mono text-[11px] text-stone">{index + 1}</span>
                    <span className="truncate text-xs font-medium text-olive">{role}</span>
                  </div>
                  <Button type="button" variant="ghost" size="icon-sm" className="shrink-0 text-stone hover:text-destructive" onClick={() => onPostingRemove(index)} disabled={disabled || entry.postings.length <= 2} title={entry.postings.length <= 2 ? i18n.t("importPage.keepTwoPostings") : i18n.t("importPage.deletePosting")}>
                    <Trash2 className="h-4 w-4" />
                  </Button>
                </div>
                <div className="grid min-w-0 grid-cols-[minmax(0,1fr)_5.5rem] gap-2 lg:grid-cols-[minmax(0,1fr)_9rem_6.5rem]">
                  <Label className="col-span-2 block min-w-0 lg:col-span-1">
                    <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.accountField")}</span>
                    <Select value={posting.account || undefined} onValueChange={(value) => onPostingChange(index, { account: value })} disabled={disabled}>
                      <SelectTrigger className={cn("h-10 w-full min-w-0 bg-panel", !posting.account.trim() && "border-destructive")} aria-invalid={!posting.account.trim()}><SelectValue placeholder={i18n.t("importPage.selectAccount")} /></SelectTrigger>
                      <SelectContent className="max-h-80">
                        {accountOptions.map((account) => <SelectItem key={account.account} value={account.account}>{formatAccountOptionLabel(account.account, account.label, account.alias)}</SelectItem>)}
                      </SelectContent>
                    </Select>
                  </Label>
                  <Label className="block min-w-0">
                    <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.amountField")}</span>
                    <Input className="h-10 bg-panel text-right tabular-nums" inputMode="decimal" value={posting.amount} onChange={(event) => onPostingChange(index, { amount: event.target.value })} disabled={disabled} placeholder="0.00" aria-invalid={!posting.amount.trim() || !Number.isFinite(Number(posting.amount))} />
                  </Label>
                  <Label className="block min-w-0">
                    <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.currencyField")}</span>
                    <Input className="h-10 bg-panel uppercase" value={posting.currency} onChange={(event) => onPostingChange(index, { currency: event.target.value.toUpperCase() })} disabled={disabled} placeholder="CNY" aria-invalid={!posting.currency.trim()} />
                  </Label>
                </div>
                <details className="mt-2 border-t border-line pt-2">
                  <summary className="cursor-pointer text-xs text-stone">{i18n.t("importPage.priceCost", { state: hasPrice ? i18n.t("importPage.priceSet") : i18n.t("importPage.priceOptional") })}</summary>
                  <div className="mt-2 grid min-w-0 grid-cols-2 gap-2 sm:grid-cols-3">
                    <Label className="block min-w-0">
                      <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.priceType")}</span>
                      <Select value={posting.priceKind ?? "none"} onValueChange={(value) => onPostingChange(index, value === "none" ? { priceKind: undefined, priceAmount: undefined, priceCurrency: undefined } : { priceKind: value as ImportPosting["priceKind"] })} disabled={disabled}>
                        <SelectTrigger className="h-9 w-full min-w-0 bg-panel"><SelectValue /></SelectTrigger>
                        <SelectContent><SelectItem value="none">{i18n.t("importPage.none")}</SelectItem><SelectItem value="unit">{i18n.t("importPage.unitPrice")}</SelectItem><SelectItem value="total">{i18n.t("importPage.totalPrice")}</SelectItem></SelectContent>
                      </Select>
                    </Label>
                    <Label className="block min-w-0">
                      <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.priceValue")}</span>
                      <Input className="h-9 bg-panel text-right tabular-nums" inputMode="decimal" value={posting.priceAmount ?? ""} onChange={(event) => onPostingChange(index, { priceAmount: event.target.value })} disabled={disabled || !posting.priceKind} />
                    </Label>
                    <Label className="block min-w-0">
                      <span className="mb-1.5 block text-xs text-stone">{i18n.t("importPage.priceCurrency")}</span>
                      <Input className="h-9 bg-panel uppercase" value={posting.priceCurrency ?? ""} onChange={(event) => onPostingChange(index, { priceCurrency: event.target.value.toUpperCase() })} disabled={disabled || !posting.priceKind} />
                    </Label>
                  </div>
                </details>
              </div>
            );
          })}
        </div>
      </section>

      <section className="bg-panel p-3">
        <div className="grid min-w-0 gap-2 text-xs leading-5 text-stone sm:grid-cols-2">
          {metaItems.map((item) => (
            <div key={item.label} className="grid min-w-0 grid-cols-[3.5rem_minmax(0,1fr)] gap-2">
              <span className="text-olive">{item.label}</span>
              <span className={cn("min-w-0", item.label === i18n.t("importPage.orderIdLabel") ? "break-all" : "break-words")}>{item.value}</span>
            </div>
          ))}
        </div>
      </section>
    </div>
  );
}

function FlowEndpoint({ label, account, raw, align = "left" }: { label: string; account: string; raw: string; align?: "left" | "right" }) {
  return (
    <div className={cn("min-w-0", align === "right" ? "text-right" : "text-left")}>
      <div className="text-[11px] text-stone">{label}</div>
      <div className="mt-1 truncate text-sm font-medium text-ink" title={account}>{account}</div>
      <div className="mt-0.5 truncate text-[11px] text-stone" title={raw}>{raw}</div>
    </div>
  );
}

function ReviewMetric({ label, value, detail, tone = "default" }: { label: string; value: string | number; detail: string; tone?: "default" | "brand" | "warn" | "muted" }) {
  return (
    <div className="min-w-0 bg-panel px-4 py-3">
      <div className="truncate text-xs text-stone">{label}</div>
      <div className={cn("mt-1 truncate font-serif text-xl font-medium leading-none tabular-nums", tone === "brand" ? "text-brand" : tone === "warn" ? "text-[var(--warning)]" : tone === "muted" ? "text-stone" : "text-ink")}>{value}</div>
      <div className="mt-1 truncate text-[11px] text-stone">{detail}</div>
    </div>
  );
}

function ImportSuccessDialog({
  open,
  result,
  onOpenChange,
  onImportAnother,
}: {
  open: boolean;
  result: CommitResult;
  onOpenChange: (open: boolean) => void;
  onImportAnother: () => void;
}) {
  const count = result.count ?? 0;
  const postDateFillCount = result.postDateFillCount ?? 0;
  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent className="gap-0 overflow-hidden border-line bg-panel p-0 sm:max-w-xl">
        <div className="px-5 pb-5 pt-6 sm:px-6 sm:pb-6">
          <div className="flex items-start gap-4">
            <div className="grid h-11 w-11 shrink-0 place-items-center rounded-full bg-[var(--selected-bg)] text-brand">
              <CheckCircle className="h-6 w-6" aria-hidden="true" />
            </div>
            <DialogHeader className="min-w-0 flex-1 text-left">
              <DialogTitle className="font-serif text-2xl font-medium leading-tight text-ink">{i18n.t("importPage.successTitle")}</DialogTitle>
              <DialogDescription className="text-sm leading-6 text-stone">
                {count > 0 ? i18n.t("importPage.successDesc", { count }) : i18n.t("importPage.successNoAdditions")}
                {postDateFillCount > 0 ? ` ${i18n.t("importPage.successPostDateFills", { count: postDateFillCount })}` : null}
              </DialogDescription>
            </DialogHeader>
          </div>

          <CommitResultDetails result={result} />

          <div className="mt-4 rounded-xl bg-paper px-3 py-2.5 text-xs leading-5 text-stone">
            {i18n.t("importPage.commitNote")}
          </div>
        </div>
        <DialogFooter className="grid grid-cols-2 gap-2 border-t border-line bg-paper px-5 py-4 sm:grid-cols-2 sm:px-6">
          <Button type="button" variant="outline" onClick={onImportAnother}>
            <FileUp className="h-4 w-4" />
            {i18n.t("importPage.importNewBill")}
          </Button>
          <DialogClose asChild>
            <Button type="button">{i18n.t("importPage.done")}</Button>
          </DialogClose>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

export function CommitResultDetails({ result }: { result: CommitResult }) {
  const rows = [
    result.outputFile ? { label: i18n.t("importPage.importFileLabel"), value: result.outputFile } : null,
    result.includeFile ? { label: i18n.t("importPage.monthIncludeLabel"), value: result.includeFile } : null,
    result.documentFile ? { label: i18n.t("importPage.originalBillLabel"), value: result.documentFile } : null,
  ].filter((row): row is { label: string; value: string } => row !== null);

  return (
    <dl data-import-success-details="true" className="mt-5 max-h-64 divide-y divide-line overflow-y-auto border-y border-line text-sm">
      <div className="grid grid-cols-[5.5rem_minmax(0,1fr)] gap-3 py-3">
        <dt className="text-stone">{i18n.t("importPage.commitTxLabel")}</dt>
        <dd className="text-right font-medium tabular-nums text-ink">{i18n.t("importPage.commitCount", { count: result.count ?? 0 })}</dd>
      </div>
      {rows.map((row) => (
        <div key={row.label} className="grid min-w-0 gap-1 py-3 sm:grid-cols-[5.5rem_minmax(0,1fr)] sm:gap-3">
          <dt className="text-stone">{row.label}</dt>
          <dd className="min-w-0 break-all font-mono text-xs leading-5 text-olive sm:text-right">{row.value}</dd>
        </div>
      ))}
    </dl>
  );
}
