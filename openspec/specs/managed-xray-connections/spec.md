# managed-xray-connections Specification

## Purpose

Определяет общую модель и безопасный lifecycle создания и проверки управляемых Xray-подключений конкретного сервера без включения параметров отдельных протоколов в общий слой.

## Requirements

### Requirement: Общая модель и независимость от типа
Managed connection SHALL иметь стабильную идентичность, принадлежность серверу, название, идентификатор поддерживаемого типа, порт и timestamps; operation/runtime состояние SHALL не означать клиентское VPN-подключение. Protocol-specific параметры, credentials, defaults, валидация и генерация конфигурации SHALL принадлежать отдельной реализации типа. Общий lifecycle и runtime SHALL не содержать условия по VLESS, REALITY, flow, UUID или transport. Добавление поддерживаемого типа SHALL использовать отдельную реализацию и описание типа без переделки server page и общего lifecycle. Заранее перечисленные будущие протоколы, plugin framework и универсальный редактор Xray config SHALL отсутствовать.

#### Scenario: Первый поддерживаемый тип
- **WHEN** пользователь выбирает VLESS + REALITY
- **THEN** общий lifecycle использует отдельную реализацию этого типа, а common metadata не содержит REALITY-specific полей

#### Scenario: Незнакомый сохранённый тип
- **WHEN** хранилище содержит тип или версию его payload, не поддерживаемые приложением
- **THEN** запись сохраняется и показывается недоступной для управления без fallback, удаления или переписывания payload

### Requirement: Защищённая persistence
Metadata, creation intent и versioned protocol payload SHALL сохраняться в существующем encrypted storage под действующим master key, с отдельным safe представлением для UI. Миграция SHALL сохранять servers, pins, timestamps и credentials; plaintext DB, замена ключа и reset неизвестной/повреждённой схемы SHALL отсутствовать. Protocol credentials и полный config SHALL не попадать в обычные логи, общий provider state, карточки или ошибки. Срок жизни DB access SHALL сохранять bounded/deferred resource cleanup.

#### Scenario: Повторное открытие
- **WHEN** приложение перезапускается после confirmed создания
- **THEN** принадлежащее серверу подключение и тот же restricted payload доступны после открытия с существующим secure key, без повторной генерации credentials

#### Scenario: Ошибка migration или master key
- **WHEN** схема/ключ не позволяют безопасно открыть или мигрировать storage
- **THEN** исходные данные сохраняются, remote apply не начинается и показывается безопасная ошибка

### Requirement: Создание только в актуальном серверном контексте
Создание SHALL требовать валидный draft, текущую verified authenticated SSH session и фактически поддерживаемую установленную версию Core. Перед mutation SHALL проверяться текущие server identity/revision/endpoint/pin, configuration snapshot и конфликтующие операции. Подготовленный intent SHALL сохраняться до remote submission; успех SHALL подтверждаться только фактическим config/runtime результатом. Автоматические установка/обновление Core, обход host-key policy и изменение чужого listener SHALL отсутствовать.

#### Scenario: Успешное создание
- **WHEN** пользователь подтверждает создание с валидными настройками на подходящем подключённом сервере
- **THEN** подготовленный config проверяется и применяется, а confirmed connection появляется с фактическими названием, типом, портом и server-side статусом

#### Scenario: Prerequisite или target изменился
- **WHEN** Core отсутствует/имеет другую версию либо target/pin/revision изменились до dispatch
- **THEN** новые mutation commands не отправляются, ложный успех не показывается и доступны понятное объяснение и возврат

### Requirement: Идемпотентность и неподтверждённый исход
Одна creation intent SHALL сохранять ID и credentials при reconciliation/повторе. Уже присутствующая идентичная managed конфигурация SHALL не дублироваться, не менять keys и не перезапускать service без необходимости. Совпадающая идентичность с отличающимся содержимым SHALL давать conflict без overwrite. После потери подтверждения SHALL показываться unconfirmed; перед следующим mutation требуется read-only reconciliation, а при сохраняющейся неопределённости mutation SHALL быть запрещён. Blind retries SHALL отсутствовать.

#### Scenario: Ответ потерян после применения
- **WHEN** SSH теряется после отправки изменения
- **THEN** intent сохраняется, UI не объявляет успех/отмену, а следующая проверка ищет фактический результат этого же ID без append нового inbound

#### Scenario: Тот же результат уже существует
- **WHEN** проверка обнаруживает inbound, идентичный сохранённому intent
- **THEN** подтверждается существующая запись без повторного создания и rotation credentials

### Requirement: Достоверные состояния и обновление
Список SHALL содержать только managed records выбранного сервера; unmanaged inbounds SHALL не импортироваться автоматически. Состояние SHALL различать создание, проверенную настройку, inactive, ошибку, отсутствие Core и unknown/unconfirmed. Checked configured состояние SHALL опираться на текущий config/runtime и type-specific listener evidence; оно SHALL не утверждать доступность из интернета или клиентский handshake. Общая кнопка обновления данных сервера SHALL обновлять эти сведения вместе с ОС/Xray. Polling, metrics, команды при locale/theme rebuild и автоматическое повторное создание SHALL отсутствовать.

Обычное открытие страницы SHALL не показывать пассивное уведомление «Исход не подтверждён» и новые незавершённые creation intents как созданные подключения. Legacy records с утраченным confirmation history SHALL сохранять доступные saved metadata без утверждения текущего configured/active состояния; это SHALL не разрешать mutation без reconciliation. Последние подтверждённые created metadata SHALL сохраняться при offline/непроверяемой readiness без утверждения актуального active статуса; подтверждённое отсутствие inbound SHALL не отображаться как существующее подключение. Неизвестность SHALL оставаться внутренним состоянием guards, а ошибка explicit операции SHALL показываться в её контексте.

#### Scenario: Offline и reconnect
- **WHEN** verified session закрывается и затем открывается новая
- **THEN** safe metadata сохраняется, live evidence сначала инвалидируется, а новый статус получается read-only проверкой текущего сервера

#### Scenario: Общее обновление
- **WHEN** пользователь обновляет данные подключённого сервера
- **THEN** обновляются ОС, Xray presence/version и managed состояния с единым progress и guards, без competing commands или false readiness



#### Scenario: Открытие существующего подключения без readiness evidence
- **WHEN** созданное ранее подключение сохранено, но текущая read-only проверка не может подтвердить runtime readiness
- **THEN** показываются его metadata без ложного configured статуса и без пассивного unconfirmed уведомления; незавершённая intent не превращается в созданный connection

### Requirement: Parent lifecycle и пределы scope
Удаление локальной server записи SHALL атомарно удалить только принадлежащие ей local metadata/payload/intents, без SSH удаления remote config. Изменение server endpoint/revision SHALL сохранять metadata, инвалидировать live status и не переносить config на другой host автоматически. Удаление Core SHALL сохранять managed records/config, обозначая недоступность. Управление пользователями и явный персональный экспорт SHALL следовать требованиям inbound-users; QR и клиентское VPN-подключение SHALL отсутствовать.

#### Scenario: Сервер удалён локально
- **WHEN** пользователь подтверждает удаление выбранного сохранённого сервера
- **THEN** его local connection данные удаляются вместе с ним, данные других серверов сохраняются и remote configuration не изменяется

#### Scenario: Адрес сервера изменён
- **WHEN** существующая server запись начинает указывать на другой endpoint
- **THEN** её записи не объявляются работающими на новом host и mutation/recreation без текущей reconciliation не запускается

### Requirement: Подтверждённое редактирование и удаление
Редактирование SHALL загружать текущие safe editable значения выбранной записи и менять только name/port/type-specific editable параметры без rotation существующих credentials или ID. Удаление SHALL требовать explicit confirmation выбранного connection и возможного Xray restart. Mutation SHALL требовать текущие server revision/endpoint/pin/session, matching owned configuration и active supported runtime; существующие неподтверждённые операции SHALL блокировать новые mutations. Canonical metadata/payload SHALL сохраняться до фактического подтверждения remote изменения; durable encrypted pending intent SHALL обеспечивать reconciliation той же операции после network/storage failure. Подтверждённое update SHALL атомарно продвигать candidate, подтверждённое delete SHALL удалять только выбранную local запись; rejected/recovered SHALL сохранять original. Уже отсутствующий owned inbound SHALL допускать bounded read-only подтверждённое local удаление без restart и без требования active service. Несовпадение чужого/изменённого inbound SHALL не допускать adoption/overwrite/delete.

#### Scenario: Редактирование созданной записи
- **WHEN** пользователь подтверждает изменение существующего managed подключения
- **THEN** старые credentials сохраняются, полный кандидат проверяется, а local значения обновляются только после подтверждённого config/runtime результата

#### Scenario: Удаление выбранного подключения
- **WHEN** пользователь подтверждает удаление unchanged owned inbound
- **THEN** удаляется только этот inbound и после фактической проверки его local запись, остальные settings и подключения сохраняются

#### Scenario: Recovery или ответ потерян
- **WHEN** apply failed либо результат edit/delete нельзя подтвердить
- **THEN** восстановленный original остаётся canonical, неизвестная intent сохраняется и повтор запрещён до read-only reconciliation без blind retries

#### Scenario: Отмена, stale context и отсутствие inbound
- **WHEN** confirmation отменён, target/pin/revision изменились либо inbound уже отсутствует
- **THEN** отменённые/устаревшие mutations не отправляются; подтверждённое отсутствие допускает только local no-op completion без service restart

#### Scenario: Изменение названия и ошибка локального сохранения
- **WHEN** изменение сохраняет remote artifact без изменений, но local commit не завершился
- **THEN** durable local-only intent допускает повторное read-only подтверждение exact desired state/readiness и local commit без restart или remote receipt; submitted remote-changing операции по-прежнему требуют собственного receipt
