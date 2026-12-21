# SnapCap — 스크린캡처 + 편집 도구

macOS용 메뉴바 앱 + CLI. 전체·영역·창·스크롤 캡처를 한 번에, 캡처 즉시 편집기가 뜹니다.

## 빌드

```bash
swift build -c release          # 빌드
./scripts/make-app.sh release   # dist/SnapCap.app 생성 (아이콘 포함)
open dist/SnapCap.app           # 실행
```

CLI 실행 파일:
- 빌드 결과: `.build/out/Products/Release/SnapCapCLI`
- 앱 번들 안: `dist/SnapCap.app/Contents/MacOS/snapcap-cli`

## GUI (메뉴바 앱)

- 메뉴바 아이콘(카메라) 클릭 → 메뉴
- 캡처가 끝나면 편집기가 바로 열립니다

### 글로벌 단축키 (기본값, 설정에서 변경 가능)

| 기능 | 기본 단축키 |
|---|---|
| 전체 화면 캡처 | ⌥⌘3 |
| 영역 캡처 (드래그) | ⌥⌘4 |
| 창 캡처 (마우스 아래 창 선택) | ⌥⌘5 |
| 스크롤 캡처 (자동 스크롤 + 이어붙이기) | ⌥⌘6 |
| 마지막 캡처 다시 편집 | ⌥⌘E |

### 편집기

도구: 선택/이동 · 화살표 · 선 · 사각형 · 타원 · 텍스트 · 말풍선 · 붓 · 마커 · 모자이크 · 블러 · 가림 · 번호
- 모든 선/도형은 손글씨(핸드드로잉) 느낌으로 렌더됩니다
- 화살표 머리는 굵기에 비례해 크게 그려집니다
- 말풍선은 선택 도구로 꼬리 끝(동그라미 핸들)을 드래그해 위치 조절
- 블러는 진짜 가우시안(두 패스), 모자이크는 픽셀화, 가림은 검정 채움

### 편집기 단축키 (동선 최소화)

| 동작 | 키 | 동작 | 키 |
|---|---|---|---|
| 선택 | V | 모자이크 | P |
| 화살표 | A | 블러 | G |
| 선 | L | 가림 | X |
| 사각형 | R | 번호 | N |
| 타원 | O | 실행 취소/다시 | ⌘Z / ⇧⌘Z |
| 텍스트 | T | 클립보드 복사 | ⌘C |
| 말풍선 | S | 삭제 | Delete |
| 붓 | B | 닫기(자동 복사) | Esc / ⌘W |

- 닫기(Esc, ⌘W, 창 닫기) 시 기본으로 **클립보드에 자동 복사**됩니다 (설정에서 끌 수 있음)
- 파일 저장은 PNG/JPEG 버튼 클릭으로 별도 진행
- 도구·색상·굵기·블러 강도는 다음 편집기에서 이어서 재사용됩니다

## 설정

메뉴바 → **설정…** 또는 설정 파일 직접 편집:
`~/Library/Application Support/SnapCap/settings.json`

- 글로벌 캡처 단축키 5종 (⌘/⌥/⌃ 조합)
- 에디터 도구 전환 키 12종 (단일 글자)
- 편집 기본값: 도구, 색상, 선 굵기, 글자 크기, 블러 반경, 모자이크 셀
- 닫을 때 자동 클립보드 복사 on/off

첫 실행 시 권한이 없으면 **초기 설정 마법사**가 뜹니다 (화면 녹화 + 접근성). 메뉴의 "권한 초기 설정"으로 다시 열 수 있습니다.

## CLI

```
snapcap-cli <command> [options]

full                  전체 화면 캡처 [--screen <n>]
window                창 캡처 [--pick | --id <n> | --name <문자열> | --front] [--list]
region                영역 캡처 [--pick | --rect x,y,w,h]
scroll                스크롤 캡처 [--pick | --rect x,y,w,h] [--steps n] [--interval s] [--scroll px]
windows               창 목록
editor <파일...>      이미지를 편집기로 열기

공통: -o/--output <경로>, --format png|jpeg, --clipboard, --no-clipboard, --delay <s>, --quiet
```

예:
```bash
snapcap-cli full -o shot.png
snapcap-cli region --pick
snapcap-cli window --name Safari
snapcap-cli scroll --rect 100,200,1200,800 --steps 40
snapcap-cli editor screenshot.png
```

저장 기본 동작: 파일 저장(~/Downloads/SnapCap-*.png) + 클립보드 복사. `--clipboard`만 있으면 클립보드만.

## 권한

- **화면 녹화**: 모든 캡처에 필요 (시스템 설정 > 개인정보 보호 및 보안 > 화면 녹화)
- **접근성(보조기능)**: 스크롤 캡처의 자동 스크롤에만 필요

## 구조

```
Sources/
  SnapCapCore/     캡처 엔진, 스티처, 편집기, 오버레이, 설정 — CLI/GUI 공유
  SnapCapCLI/      CLI 실행파일
  SnapCapApp/      메뉴바 GUI 실행파일
scripts/
  make-app.sh      .app 번들 생성 (아이콘 포함)
  make-icon.sh     icns 생성
  make-icon.swift  아이콘 렌더
```

- 캡처: ScreenCaptureKit (macOS 14+)
- 스크롤 캡처: CGEvent 자동 스크롤 + 프레임 간 시프트 매칭으로 중복 없이 세로 이어붙이기
- 요구 사항: macOS 14 이상
