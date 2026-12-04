# server-connection Specification

## Purpose
Определяет автоматическое SSH подключение при входе в страницу сохранённого сервера и явную безопасную перезагрузку с ограниченными ресурсами, без сбора метрик и автоматических повторов.

## Requirements

### Requirement: Однократное подключение при входе
Каждый новый вход в detail SHALL начинать одну automatic connection attempt выбранного saved server. Список, bootstrap и простое создание provider SHALL не запускать сеть. Theme/locale/revision rebuild текущей entry SHALL не дублировать connect. Failure, cancel, manual disconnect и background/resume SHALL не запускать auto retry; пользователь SHALL иметь manual retry/connect/disconnect по состоянию. Возврат после ухода из detail SHALL быть новой entry.

#### Scenario: Новая страница и rebuild
- **WHEN** пользователь открывает detail и затем меняет theme/locale
- **THEN** connect начинается один раз, текущая attempt/session/prompt сохраняется без повторной сети

#### Scenario: Отказ или отключение
- **WHEN** attempt завершается failure/cancel/disconnect либо приложение возвращается из background
- **THEN** новое подключение выполняется только явным действием пользователя либо новым входом в detail

### Requirement: Progress и live status без измерений
Handshake/auth SHALL иметь видимый локализованный semantic preloader/status в palette приложения. Connected SHALL означать live verified authenticated SSH session; отсутствие collector SHALL не препятствовать connected status. Производственная connection SHALL не выполнять remote metric reads, хранить telemetry/history или запускать polling. Завершение session SHALL снимать connected status и сохранять безопасные действия по состоянию.

#### Scenario: Pending auth и успешное подключение
- **WHEN** handshake/auth выполняется, затем успешно завершается
- **THEN** progress виден до завершения, после ограниченного однократного определения ОС появляется connected status без metrics/polling; недоступность сведений об ОС не блокирует live authenticated session

#### Scenario: Session разорвана
- **WHEN** live session завершается
- **THEN** connected снимается без auto reconnect и без metric/stale UI

### Requirement: Сохранённые trust и auth guarantees
Host-key signature и canonical IP/port pin SHALL проверяться до credentials/commands. Unknown host SHALL требовать explicit trust с OpenSSH-style SHA256 fingerprint; cancel SHALL не сохранять pin/передавать credentials. Changed saved key SHALL требовать отдельное explicit confirmation с endpoint, прежним и новым типами/SHA256 fingerprints и предупреждением о смене идентичности. До подтверждения credentials и commands SHALL не передаваться новому host. Replacement SHALL быть атомарным только для current record/revision/endpoint и всё ещё совпадающего прежнего pin (type и fingerprint); исчезнувший либо изменившийся pin SHALL не перезаписываться. Cancel SHALL сохранять прежний pin. После подтверждения новая authentication SHALL проверять точно подтверждённый ключ обычным verifier; probe-to-connect change/rekey SHALL отказывать без автоматической замены или fallback. Reviewed encrypted storage/pins/revision guards и selected secret bytes SHALL сохраняться. Supported plain/encrypted OpenSSH/PKCS1 и plain SEC1 auth SHALL сохраняться; passphrase SHALL оставаться local/transient/obscured, unsupported/encrypted SEC1 и malformed key SHALL давать safe usable errors без fallback. Provider/UI/logs SHALL не содержать secrets, raw errors/banner/stderr.

#### Scenario: Unknown или changed host key
- **WHEN** auto connect встречает неизвестный либо несовпадающий ключ
- **THEN** неизвестный ключ ждёт explicit trust, а изменившийся ключ — отдельное подтверждение замены; до подтверждения auth/commands заблокированы и pin не изменён

#### Scenario: Passphrase и безопасная ошибка
- **WHEN** supported encrypted key требует passphrase либо lower layer возвращает секретный sentinel
- **THEN** ввод существует только локально, retry/cancel доступны, observable state/UI/logs содержат только безопасное локализованное сообщение

#### Scenario: Подтверждённая смена ключа
- **WHEN** пользователь подтверждает новый fingerprint для неизменившейся записи и прежнего pin
- **THEN** сохраняется только подтверждённый ключ и новое подключение проверяет его до authentication/commands

#### Scenario: Устаревшее подтверждение или повторная смена
- **WHEN** запись/endpoint/прежний pin изменился, confirmation отменён либо host предъявляет другой ключ после подтверждения
- **THEN** устаревшее действие не перезаписывает pin и не запускает authentication/commands с неподтверждённым ключом

### Requirement: Подтверждённый однократный reboot
Reboot SHALL быть доступен только current verified connected session неизменённой записи после confirmation с именем сервера. Cancel confirmation SHALL не выполнять command и сохранять connection. Подтверждение SHALL отправлять одну fixed bounded Linux reboot command без пользовательской интерполяции, PTY, remote interactive sudo/polkit prompts, provisioning/privilege changes/force fallback. Duplicate confirmation/pending actions SHALL не дублировать запрос. Existing root/sudo права SHALL использоваться, включая password-authenticated sudo. Confirmation SHALL объяснять использование сохранённого SSH password для password auth и предоставлять optional локальный obscured sudo-password override; для key auth optional локальный ввод SHALL позволять sudo authentication без сохранения пароля. Пароль SHALL передаваться только через stdin verified SSH channel после подтверждения и проверки current record, без command args/env/interpolation/логов/provider state. Пустой ввод при key auth SHALL использовать существующие root/NOPASSWD права. Пароль свыше4096 UTF-8 bytes без protocol LF или непредставимый в single-line sudo protocol SHALL давать безопасный отказ до любого remote command, включая native sudo permission preflight, без trim/искажения секрета. Unsupported system/tools, неверный пароль и denied rights SHALL давать safe localized refusal без автоматического password fallback/retry.

#### Scenario: Отмена или недоступная session
- **WHEN** пользователь отменяет confirmation либо live verified session отсутствует/record revision изменилась
- **THEN** reboot command не отправляется

#### Scenario: Confirm и duplicate
- **WHEN** пользователь подтверждает reboot и повторяет действие во время pending operation
- **THEN** выполняется ровно одна fixed command и повтор блокируется

#### Scenario: Недостаточные права
- **WHEN** Linux user не имеет разрешённых sudo прав либо предоставленный sudo пароль неверен
- **THEN** показывается safe localized rejection без remote terminal prompt, настройки sudoers, автоматической смены пароля или альтернативных destructive commands

#### Scenario: Password-authenticated sudo
- **WHEN** пользователь подтверждает reboot записи с password auth без override
- **THEN** selected сохранённый пароль читается только для текущего действия, передаётся в stdin единственной команды, отсутствует в observable state/logs и освобождается после действия

#### Scenario: Локальный sudo пароль
- **WHEN** пользователь вводит sudo password override в confirmation, меняет theme/locale либо отменяет диалог
- **THEN** obscured local value сохраняется только в открытом диалоге; cancel не читает сохранённый secret и не отправляет reboot, закрытие очищает ввод без persistence

#### Scenario: Отмена перед отправкой и неподдерживаемый пароль
- **WHEN** запись изменилась или entry закрылась во время чтения sudo credentials, либо пароль содержит CR/LF/NUL или превышает4096 UTF-8 bytes
- **THEN** secret не передаётся в старую session, remote reboot command не отправляется и неподдерживаемый ввод получает безопасное локализованное сообщение

### Requirement: Честный reboot outcome и cleanup
Explicit successful exit SHALL означать accepted request, а не verified completed reboot. Missing exit status, signal, drop, timeout или overflow после начала попытки SHALL давать unknown/unconfirmed outcome без false success и повторной команды. Submitted attempt SHALL завершать local session bounded cleanup. Automatic reconnect/reboot retry SHALL отсутствовать; новый запрос SHALL требовать manual connection и нового confirmation. Back/background/cancel ожидания SHALL освобождать ресурсы, не заявляя отмену уже отправленного remote reboot.

#### Scenario: Принятый запрос
- **WHEN** fixed command возвращает explicit exit0
- **THEN** UI сообщает, что запрос отправлен/принят, session закрывается и подтверждённое завершение reboot не заявляется

#### Scenario: Потерянный результат
- **WHEN** transport исчезает без exit status либо operation истекает/превышает output limit
- **THEN** UI показывает неизвестный результат, resources освобождены, command и connection не повторяются автоматически

### Requirement: Изоляция lifecycle и VM verification
Уход/редактирование/подтверждённое удаление/revision change/background SHALL закрывать channels/client/socket/worker и прекращать pending connection ожидания. На Windows visible inactive (потеря input focus без скрытия окна) SHALL сохранять ongoing connection/session/prompt без повторной authentication. Hidden, paused и detached SHALL считаться настоящим background и закрывать ресурсы; прежняя консервативная mobile inactive policy SHALL сохраняться. Cleanup SHALL быть bounded/idempotent, late completion SHALL не оживлять старую entry или запускать commands. Existing deferred storage close SHALL сохраняться. Real destructive verification SHALL направляться только на явно разрешённую unique saved test VM после automated checks и targeted read-only safety review; одна reboot command и actual changed boot identity SHALL быть проверены отдельно от SSH disconnect, без host/Hyper-V/provision/privilege changes и secret/raw report dump.

#### Scenario: Late auth или reboot completion
- **WHEN** entry закрыта при pending operation
- **THEN** поздние ресурсы освобождаются и результат не изменяет новую entry/session

#### Scenario: Реальная проверка reboot
- **WHEN** approved opt-in harness выполняет единственный reboot saved test VM
- **THEN** success требует changed boot identity после bounded verification reconnect, а отказ прав/недоступность/неизменённый boot даёт честное ограничение без повторного reboot или repair

#### Scenario: Password-assisted native reboot и ОС
- **WHEN** reviewed opt-in harness проверяет existing unique saved test с existing matching pin
- **THEN** фактическая ОС определяется из production session, sudo permission preflight использует только transient выбранный пароль через stdin при необходимости; ровно один production reboot и changed boot identity подтверждаются без вывода OS/raw output/endpoint/secrets и без изменения прав

#### Scenario: Видимое Windows-окно без фокуса
- **WHEN** открытая Windows-страница сервера переходит из resumed в inactive и обратно без скрытия окна
- **THEN** текущая attempt/session сохраняется, новое подключение не запускается и inactive сам по себе не отключает сервер

#### Scenario: Настоящее background
- **WHEN** приложение скрыто, paused/detached либо пользователь уходит со страницы
- **THEN** prompts/pending actions и ресурсы освобождаются, поздние результаты игнорируются, автоматического reconnect при resume нет

### Requirement: Однократное определение операционной системы
После каждого successful verified SSH authentication приложение SHALL автоматически один раз читать OS identification через fixed bounded read-only command. Данные SHALL разбираться как текст без source/eval/variable expansion; /etc/os-release SHALL иметь приоритет, /usr/lib/os-release SHALL использоваться только при отсутствии первого файла. Название SHALL использовать PRETTY_NAME либо NAME с VERSION_ID; при недоступных или malformed полях и подтверждённом Linux SHALL показываться Linux, иначе локализованное «Нет данных». UTF-8, размер/длина и отсутствие управляющих символов SHALL проверяться; stderr/raw failures SHALL не попадать в UI/state/logs. Явное ручное обновление данных сервера SHALL повторно читать ОС тем же bounded read-only способом; theme/locale rebuild SHALL не инициировать чтение. Метаданные SHALL принадлежать текущей entry/session, не сохраняться в DB и не запускать polling/history. Недоступность OS metadata при живой authenticated session SHALL не отключать доступные SSH/reboot действия; late results после disconnect/revision/disposal SHALL игнорироваться.

#### Scenario: Известная ОС
- **WHEN** verified session возвращает valid PRETTY_NAME либо NAME/VERSION_ID
- **THEN** информация показывает действительное название и версию ОС без повторных reads при theme/locale rebuild

#### Scenario: Fallback и malformed metadata
- **WHEN** os-release отсутствует/недоступен либо содержит malformed/oversized/control-character данные
- **THEN** показывается безопасный Linux fallback только при подтверждённом Linux, иначе «Нет данных», без raw output и без потери живого authenticated подключения

#### Scenario: Timeout и late OS result
- **WHEN** OS read истекает либо entry/record/session меняется до завершения
- **THEN** info channel освобождается bounded, результат прежней entry не публикуется и collector/polling/reconnect не запускается

### Requirement: Общее обновление данных сервера
На подключённой странице SHALL быть единое действие «Обновить данные сервера», которое обновляет ОС и фактические наличие/версию Xray текущей verified session. Действие SHALL быть read-only, без sudo, metrics, polling, автоматической установки или reconnect. Во время refresh SHALL быть видимый progress, duplicate refresh и конфликтующие actions SHALL блокироваться. Между этапами SHALL проверяться current entry/record/session и pin; после disconnect/revision/background поздние данные SHALL не публиковаться. Неудача чтения SHALL давать безопасное неизвестное состояние соответствующих сведений без ложного успеха или сохранения устаревших значений как актуальных. Back/disconnect SHALL оставаться доступны.

#### Scenario: Обновление текущих данных
- **WHEN** пользователь запускает общее обновление в live verified connected session
- **THEN** последовательно перечитываются ОС и наличие/CLI version Xray, UI показывает progress и актуальные результаты без отдельной кнопки Xray refresh

#### Scenario: Отмена, ошибка и дублирование
- **WHEN** во время refresh пользователь повторяет действие, отключается или запись/session меняются
- **THEN** duplicate не отправляет новые commands, поздние сведения не публикуются, прежнее действие не продолжается на другом сервере
