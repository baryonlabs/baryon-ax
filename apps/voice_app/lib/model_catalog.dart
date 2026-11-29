/// 홍교수 Top-10 대화 모델 카탈로그.
///
/// 목록이 도착하면 [kModelCatalog] 에만 ModelEntry 를 추가하면 됩니다.
/// UI 코드(model_catalog_page.dart)는 이 파일을 읽기만 하므로 건드리지 않아도 됩니다.
///
/// 각 항목의 필드:
///   id          고유 식별자 (변경하지 말 것 — 설치 상태를 추적하는 키)
///   displayName 화면에 표시할 이름
///   description 한 줄 설명
///   family      모델 패밀리 (예: 'Qwen', 'Llama', 'Mistral')
///   sizeLabel   파라미터 크기 표시 (예: '7B', '13B', '70B')
///   downloadUrl 직접 다운로드 URL — 비어 있으면 "설치 불가" 표시
///   sizeBytes   다운로드 크기(바이트) — 진행률 표시용, 모르면 null
///   tags        검색/분류용 태그 (예: ['한국어', '코딩', '빠름'])
library;

class ModelEntry {
  const ModelEntry({
    required this.id,
    required this.displayName,
    required this.description,
    this.family = '',
    this.sizeLabel = '',
    this.downloadUrl = '',
    this.sizeBytes,
    this.tags = const [],
  });

  /// Unique stable key — used to track install state in SharedPreferences.
  final String id;

  /// Name shown in the model list UI.
  final String displayName;

  /// One-line description of the model's strengths.
  final String description;

  /// Model family shown as a subtitle chip (e.g. 'Qwen', 'Llama').
  final String family;

  /// Parameter size label shown in the UI chip (e.g. '7B').
  final String sizeLabel;

  /// Direct download URL.  Empty string means not yet available for install.
  final String downloadUrl;

  /// Expected compressed download size in bytes.  null = unknown.
  final int? sizeBytes;

  /// Tags for filtering/display (e.g. ['한국어', '코딩', '빠름']).
  final List<String> tags;

  /// True when a download URL has been provided.
  bool get isAvailable => downloadUrl.isNotEmpty;
}

// ─────────────────────────────────────────────────────────────────────────────
// ★ 홍교수 Top-10 목록이 도착하면 여기에 ModelEntry 를 추가하세요.
//   나머지 코드는 건드리지 않아도 됩니다.
// ─────────────────────────────────────────────────────────────────────────────

/// The catalog of installable conversation models.
///
/// Currently empty — waiting for the 홍교수 Top-10 list.
/// Add entries below when the list arrives; the UI adapts automatically.
const List<ModelEntry> kModelCatalog = [
  //
  // ── 형식 (실제 모델/URL 로 교체하세요) ──────────────────────────────────
  //
  // ModelEntry(
  //   id: 'qwen2.5-7b-instruct-q4',
  //   displayName: 'Qwen 2.5 7B Instruct',
  //   description: '한국어 지시 수행에 강한 경량 모델. 일반 대화·요약에 적합.',
  //   family: 'Qwen',
  //   sizeLabel: '7B',
  //   downloadUrl: 'https://huggingface.co/.../qwen2.5-7b-instruct-q4_k_m.gguf',
  //   sizeBytes: 4_368_000_000,
  //   tags: ['한국어', '경량', '빠름'],
  // ),
  //
  // ModelEntry(
  //   id: 'llama3.1-8b-instruct-q4',
  //   displayName: 'Llama 3.1 8B Instruct',
  //   description: '메타 오픈 모델. 영어·코드에 강함.',
  //   family: 'Llama',
  //   sizeLabel: '8B',
  //   downloadUrl: 'https://huggingface.co/.../Meta-Llama-3.1-8B-Instruct-Q4_K_M.gguf',
  //   sizeBytes: 4_920_000_000,
  //   tags: ['영어', '코딩'],
  // ),
];
