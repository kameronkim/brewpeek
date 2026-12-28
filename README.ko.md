<h1><img src="BrewPeek/Resources/AppIcon.png" alt="" width="64" height="64" align="absmiddle"> BrewPeek</h1>

**Homebrew로 설치한 패키지를 한눈에.**

BrewPeek는 Homebrew 패키지를 한곳에서 살펴보고 관리할 수 있는 macOS 앱입니다.

[English manual](README.md)

![BrewPeek 설치 현황과 패키지 목록](docs/images/brewpeek-overview.png)

## 시작하기

Homebrew가 설치된 Apple Silicon Mac에서 사용할 수 있습니다. [GitHub Releases](https://github.com/kameronkim/brewpeek/releases)에서 BrewPeek를 내려받아 압축을 풀고 `BrewPeek.app`을 실행하세요.

앱 메뉴와 기본 대화상자는 한국어와 영어를 지원하며, 패키지 목록은 영어로 표시됩니다.

## 패키지 목록

화면 상단에서 설치된 패키지 수와 Formula·Cask 구성, Cellar 사용량을 확인할 수 있습니다.

| 화면 | 표시하는 항목 |
|---|---|
| Updates | 업데이트할 수 있는 패키지 |
| Library | 설치된 패키지 |
| Notes | 메모가 있는 설치 패키지 |

## 검색과 필터

패키지 이름, 설명, 카테고리, Tap 또는 메모 내용으로 검색할 수 있습니다.

**Library**에서는 설치 범위를 선택할 수 있습니다.

| 범위 | 표시하는 항목 |
|---|---|
| Direct | 직접 설치를 요청한 기록이 있는 Formula와 Cask |
| All | 설치된 모든 패키지 |
| Leaf | Homebrew가 Leaf로 분류한 Formula |
| Dependency | Leaf로 분류되지 않은 Formula |

## 패키지 상세 정보

| 표시 | 의미 |
|---|---|
| Installed | 현재 설치된 버전 |
| Available | 업데이트할 수 있는 버전 |
| DEPRECATED | Homebrew에서 사용 중단 예정으로 표시한 패키지 |
| SECURITY REVIEW | Homebrew가 미해결 취약점을 보고한 Formula |

패키지 행을 누르면 상세 정보 창이 열립니다.

| 항목 | 내용 |
|---|---|
| Category / Install origin | 패키지 카테고리와 직접 설치 요청 여부 |
| Homepage / Source tap | 프로젝트 홈페이지와 패키지를 제공하는 저장소 |
| Dependencies | 해당 패키지가 사용하는 의존 패키지 |
| Used by · Installed formulae | 해당 패키지를 사용하는 설치된 Formula. 메모를 작성한 Formula는 이름 아래에 메모가 표시됩니다. |
| Disk usage / Installed path | Homebrew 설치 파일의 용량과 경로 |
| Actual app | 앱 번들이 있는 Cask에서 확인한 실제 앱의 버전·경로·용량 |
| Security · Homebrew | 미해결 항목의 보고된 버전, 취약점 번호 링크와 심각도 |

**Installed path** 또는 **Actual app**의 경로를 클릭하면 Finder에서 해당 폴더나 앱을 확인할 수 있습니다.

## 패키지 메모

패키지 상세에서 **Add note**로 작성한 메모는 목록의 패키지 이름 아래에 표시됩니다. **Manage notes**에서 모든 메모를 관리할 수 있습니다.

## 패키지 업데이트

| 기능 | 사용 방법 |
|---|---|
| 개별 업데이트 | 패키지 옆의 **Update** 선택 |
| 선택 업데이트 | **Updates**에서 **Select**를 누르고 원하는 패키지를 선택한 뒤 **Update** 선택 |
| 전체 업데이트 | **Update all**을 선택해 검색이나 필터와 관계없이 전체 업데이트 대상 확인 |
| 대기열 추가 | 업데이트 진행 중 다른 패키지 옆의 **Queue** 선택 |

**업데이트 확인**

확인 창에서 기존 버전과 새 버전, 함께 변경되는 의존성을 확인한 뒤 **Update**를 누르면 설치가 시작됩니다.

**업데이트 대기열**

**Queued ×**로 대기열에서 제외할 수 있습니다. 현재 작업이 끝나면 **Review**에서 남은 패키지를 확인하고 다음 업데이트를 시작합니다.

**실행 중인 앱**

**Quit app**으로 종료를 요청하고 앱이 닫히면 **Retry**를 누르세요. 업데이트 후 **Reopen**으로 다시 열 수 있습니다.

**완료 후 종료**

대기 중인 업데이트가 없을 때는 **Quit when finished**로 종료를 예약할 수 있습니다. 업데이트를 위해 닫은 앱을 종료 전에 다시 열도록 선택할 수 있습니다.

업데이트나 삭제 중 관리자 권한이 필요한 경우 macOS 계정 비밀번호를 요청합니다. 비밀번호는 저장하지 않습니다.

## 메뉴 막대 및 자동 확인

**BrewPeek** 앱 메뉴에서 **메뉴 막대에 유지**를 켜면 창을 닫아도 6시간마다 패키지 업데이트를 확인합니다. BrewPeek를 종료하면 백그라운드 확인도 중지됩니다.

| 메뉴 | 기능 |
|---|---|
| BrewPeek 열기 | 패키지 목록 열기 |
| 패키지 업데이트 확인 | 즉시 업데이트 확인 |
| 메뉴 막대에 유지 | 창을 닫아도 메뉴 막대에 유지 |
| 로그인 시 실행 | Mac 로그인 시 자동 실행 (macOS 13 이상) |

## 패키지 삭제와 구버전 정리

패키지 상세 정보의 **Uninstall**로 Cask와 직접 설치한 Formula를 삭제할 수 있습니다. 패키지와 함께 정리할 불필요한 의존성을 확인한 뒤 진행합니다. 공유 의존성과 직접 설치한 의존성은 유지됩니다.

여러 버전이 설치된 Formula는 **Manage versions**에서 정리할 구버전을 선택할 수 있습니다. 삭제 가능 여부는 Homebrew의 기준을 따르며, 사용 중이거나 다른 패키지에 필요한 버전은 유지됩니다. 이 작업에서는 패키지 캐시와 의존성을 삭제하지 않습니다.

## 환경 정보 확인

화면 오른쪽 위의 **Environment**에서 Homebrew 버전과 설치 경로, Mac 환경, Cellar와 Caskroom의 사용량, 추가로 등록한 Tap을 확인할 수 있습니다.

## 새로고침

**Refresh**를 누르면 설치 정보와 업데이트 가능 여부를 다시 확인합니다.

## BrewPeek 제거

**BrewPeek** 메뉴에서 **BrewPeek 제거…** 를 선택하고 확인하면 앱과 저장 데이터가 휴지통으로 이동하고 자동 실행 설정이 해제됩니다. Homebrew로 설치한 패키지는 유지됩니다.
