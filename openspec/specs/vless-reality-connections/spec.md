# vless-reality-connections Specification

## Purpose

Определяет первый поддерживаемый тип managed подключения VLESS + REALITY с автоматически сформированными credentials, безопасными defaults и проверкой target перед изменением сервера.

## Requirements

### Requirement: Простая форма и валидные настройки
Тип VLESS + REALITY SHALL требовать только непустое название и необязательный целый порт 1–65535 с default 443. Занятый порт SHALL приводить к понятной ошибке без остановки чужого service или скрытого выбора другого порта. Target hostname и SNI SHALL быть видимыми обычными полями с безопасными автоматически заполненными defaults без advanced block; target port в этой реализации SHALL быть 443. Raw JSON, ввод обязательных keys/UUID/shortId и произвольные protocol/flow/transport combinations SHALL не требоваться.

Форма SHALL не показывать информационное уведомление об автоматически создаваемых ключах и безопасных параметрах.

#### Scenario: Только название
- **WHEN** пользователь задаёт название и оставляет дополнительные поля по умолчанию
- **THEN** все необходимые technical параметры формируются автоматически, а создание допускается после проверок default порта и target

#### Scenario: Ошибка настроек
- **WHEN** название пустое, порт невалиден/занят либо advanced значения не проходят проверку
- **THEN** форма сохраняет введённые данные и показывает относящуюся к полю безопасную ошибку без remote apply



#### Scenario: Видимые target и SNI
- **WHEN** открыта форма создания или редактирования
- **THEN** target и SNI доступны непосредственно вместе с name/port, без раскрытия advanced настроек и без key/defaults уведомления

### Requirement: Автоматические protocol параметры
Реализация типа SHALL автоматически формировать независимые CSPRNG UUID v4, X25519 key pair и непустой случайный 8-byte shortId; применять RAW/TCP, REALITY security, `xtls-rprx-vision`, `decryption: none`, отключённый debug и PROXY header. Credentials SHALL быть уникальны для нового connection intent и сохраняться при повторе этой intent. Первоначальный generated VLESS credential SHALL сохраняться внутренним техническим параметром inbound. Именованные пользователи SHALL иметь независимые CSPRNG UUID v4, flow `xtls-rprx-vision` и stable opaque identities; их credentials SHALL сохраняться при reconciliation и редактировании inbound. Поддержка SHALL проверяться на единственной Freely-supported Core version без latest/автообновления.

#### Scenario: Подготовлен первый inbound
- **WHEN** VLESS + REALITY intent готова к применению
- **THEN** она содержит валидные автоматически сформированные keys/UUID/shortId и совместимые defaults, без пользовательского ввода этих значений

#### Scenario: Reconciliation той же intent
- **WHEN** пользователь проверяет исход ранее отправленного создания
- **THEN** используются прежние generated credentials и новый inbound/новая key pair не создаются

### Requirement: Проверка REALITY target из сервера
Default target SHALL задаваться централизованно в реализации типа и проходить ту же проверку, что пользовательский target. Target/SNI SHALL иметь допустимый hostname формат без URL, userinfo, shell/path fragments или unix sockets. DNS-resolution SHALL не вести к localhost, private/link-local/multicast/metadata или самому управляемому серверу. Bounded проверка из сервера SHALL подтвердить достижимость разрешённого public target, TLS 1.3, certificate chain/hostname для SNI и ALPN h2 до применения. Проверенный адрес SHALL использоваться в target, чтобы повторное разрешение не обходило проверку. Проверка SHALL не отключать certificate verification, не устанавливать packages и не сканировать произвольные порты.

#### Scenario: Default target подходит
- **WHEN** выбранный по умолчанию target успешно проходит DNS/address/TLS/SNI/ALPN проверки на данном сервере
- **THEN** он допускается в подготовленный inbound без дополнительных действий нетехнического пользователя

#### Scenario: Target не подходит
- **WHEN** target недоступен, имеет запрещённый адрес, неподходящие TLS/certificate/ALPN либо проверку невозможно выполнить
- **THEN** live config/service не меняются, форма объясняет проблему и позволяет указать другой target в видимых полях target/SNI без unsafe fallback

### Requirement: Совместимый artifact и секреты
Protocol-specific подготовка SHALL выдавать корректный tagged VLESS + REALITY artifact для полного candidate validation. Listener SHALL соответствовать адресному семейству управляемого сервера; тип SHALL подтверждать требуемый listener после применения. Private key, VLESS UUID, shortId и client-side key material SHALL оставаться restricted transient/encrypted данными, без UI карточек, raw diagnostics, обычных logs или secret shell arguments; только явный персональный export SHALL выдавать UUID выбранного именованного пользователя, public key/password и shortId, никогда private key. Handshake target preflight SHALL не заменять full Xray config test и service verification.

#### Scenario: Невалидный итоговый кандидат
- **WHEN** target подходит, но installed Core отвергает merged config
- **THEN** подключение не объявляется созданным и прежняя рабочая конфигурация сохраняется

#### Scenario: Ошибка содержит секрет
- **WHEN** key generation, parser или Xray CLI возвращают output со значениями credentials
- **THEN** observable ошибка содержит только безопасную категорию и секретные строки не публикуются

### Requirement: Сохранение protocol identity при редактировании
Изменение настроек SHALL сохранять внутренний UUID, всех именованных пользователей с их UUID, X25519 keys, shortId, flow и transport существующего подключения; новый target/SNI SHALL проходить ту же public-address/TLS/certificate/ALPN проверку, что создание. Prefill SHALL показывать сохранённый исходный target hostname; legacy payload без hostname SHALL честно показывать retained public IP. Только неизменённый legacy IP SHALL допускать повторную TLS/SNI проверку без DNS; изменённый target SHALL соответствовать нормальной hostname/address policy. Current owned listener SHALL исключаться из port-conflict проверки только при неизменённом порте и доказанном matching owned inbound; чужие listeners SHALL не освобождаться автоматически.

#### Scenario: Prefill и изменение target
- **WHEN** пользователь редактирует порт, target или SNI существующего подключения
- **THEN** форма содержит текущие безопасные значения, target заново проверяется, а credentials не меняются

#### Scenario: Legacy target без hostname
- **WHEN** редактируется legacy payload с сохранённым target IP
- **THEN** показывается реальный сохранённый IP без выдуманного hostname; прежний IP допускается только после fresh address/TLS checks, а новый target требует hostname policy
