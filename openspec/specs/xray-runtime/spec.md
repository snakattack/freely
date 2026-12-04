# xray-runtime Specification

## Purpose

Определяет protocol-agnostic управление фактической конфигурацией и состоянием установленного Xray Core через проверенную SSH-сессию с сохранением существующих настроек и безопасным применением.

## Requirements

### Requirement: Поддерживаемый runtime и фактическое discovery
Runtime SHALL отличать CLI installation/version, effective configuration layout и service state; один обнаруженный executable SHALL не означать готовое подключение. Начальная поддержка SHALL ограничиваться стандартным single-file Linux/systemd layout единственной Freely-supported версии. Custom/unknown service, hooks, instances, symlinks, multiple configs/env overrides, невалидный/слишком большой/неподдерживаемый config и непроверяемые permissions SHALL давать безопасный отказ без adoption, upgrade или изменения unit.

#### Scenario: Поддерживаемая существующая установка
- **WHEN** обнаружена подходящая установка с валидным standard config, созданным вручную либо Freely
- **THEN** runtime допускает добавление managed artifact, сохраняя все существующие settings

#### Scenario: Другой layout или версия
- **WHEN** effective runtime/layout/version нельзя подтвердить как поддерживаемый
- **THEN** creation не меняет installation/service/config и показывает отличие/ограничение без automatic repair

### Requirement: Сохранение существующих настроек
Добавление SHALL сохранять значения и порядок существующих inbounds и их tags, routing, outbounds, DNS, policy и неизвестные поля, дополняя config только owned contribution новой intent. Duplicate JSON keys и значения, которые невозможно сохранить без потери точности, SHALL отклоняться. На пустом installer bootstrap SHALL допускаться минимальная initial configuration; непустые existing outbounds/routing SHALL не заменяться defaults. Unmanaged nodes SHALL не импортироваться, не удаляться и не считаться принадлежащими Freely.

#### Scenario: В config есть чужие подключения
- **WHEN** создаётся managed connection рядом с existing inbounds/settings
- **THEN** owned inbound добавляется без изменения прежних значений и traffic policy, а неизвестные nodes сохраняются

#### Scenario: Identical или конфликтующий owned tag
- **WHEN** тот же stable identity tag уже имеется в snapshot
- **THEN** совпадающий intent подтверждается без повторной записи, а отличающийся даёт conflict без overwrite

### Requirement: Проверка полного candidate до применения
Runtime SHALL проверять полный merged candidate установленным Core в config-test режиме до замены live configuration. Успех проверки target/JSON или отдельного inbound SHALL быть недостаточен. Nonzero exit, signal, timeout, missing exit status либо output-limit failure SHALL запрещать apply и сохранять предыдущую рабочую конфигурацию/service. Полный candidate SHALL не публиковаться в logs/UI/errors.

#### Scenario: Кандидат отвергнут
- **WHEN** Core не подтверждает корректность полной конфигурации
- **THEN** live config не заменяется и service не перезапускается

#### Scenario: Проверка успешна
- **WHEN** полный кандидат проверен, guards актуальны и конфликтов нет
- **THEN** допускается отдельный bounded apply с последующей фактической проверкой результата

### Requirement: Сериализация, guarded apply и честный статус
Freely mutations SHALL сериализоваться локально и на сервере; snapshot revision/digest, target и effective service identity SHALL повторно проверяться перед commit. Выявленный external drift SHALL запрещать overwrite; concurrent сторонние writers без общей координации SHALL не считаться поддерживаемыми. Live replacement SHALL быть atomic, с защищённой предыдущей копией. Existing service SHALL применить конфигурацию без изменения unit/user/capabilities; success SHALL требовать новый runtime process, подтверждённый active state, candidate config и type-specific readiness evidence. Exit0 от service command SHALL быть недостаточен.

#### Scenario: Две Freely операции либо внешний drift
- **WHEN** одновременно поступают mutation либо config/layout меняются после snapshot
- **THEN** Freely исключает конкурирующие submissions или возвращает conflict, не объявляя прежний snapshot актуальным

#### Scenario: Service не подтвердил кандидат
- **WHEN** replacement/restart завершились, но runtime/candidate/readiness не подтверждены
- **THEN** ready/success не публикуется и применяется ограниченное recovery либо честный unconfirmed outcome

### Requirement: Recovery и reconciliation
Доказанный apply failure SHALL допускать ограниченное восстановление предыдущего config и прежнего service state только при подтверждении, что текущий файл всё ещё принадлежит неуспешной операции. Поздние чужие изменения SHALL не затираться. Network loss после submission, невозможность подтвердить restoration или service outcome SHALL давать unconfirmed с сохранённой identity и read-only reconciliation; blind restart/reapply/rollback retries SHALL отсутствовать. Cleanup SHALL удалять только собственные temporary artifacts, не чужие config/logs.

#### Scenario: Безопасное восстановление
- **WHEN** application failed и на сервере остаётся именно записанный candidate
- **THEN** прежний config/service восстанавливаются bounded, а создание не выдаётся за успешное

#### Scenario: Исход неизвестен или файл изменён
- **WHEN** связь потеряна либо recovery встречает чужое новое состояние
- **THEN** destructive повтор не запускается, intent сохраняется и состояние требует read-only проверки

### Requirement: Protocol и security boundaries
Runtime SHALL принимать подготовленную конфигурацию и generic expected identity/revision без генерации protocol keys, target, UUID, flow или transport и без protocol branches. Все операции SHALL использовать существующий guarded SSH executor и current auth/trust/lifecycle rules; user values/credentials SHALL не интерполироваться в shell commands. Config/payload SHALL передаваться validated restricted input; private material SHALL сохраняться в encrypted storage и remote files, доступных только root/необходимому service account. Errors SHALL различать unsupported runtime, config conflict/invalidity, permission failure, apply/recovery failure и unconfirmed без raw secret output. System firewall/routing/DNS, privilege policy, service installation и host infrastructure SHALL не изменяться.

#### Scenario: Закрытая либо устаревшая session
- **WHEN** session/record/pin перестают быть актуальны до очередного dispatch
- **THEN** новая command не отправляется и late result не изменяет новую страницу/сессию

#### Scenario: Недостаточно прав или безопасных prerequisites
- **WHEN** config/service action нельзя выполнить в допустимых permissions/bounds
- **THEN** runtime отказывает без sudoers/security-control changes и не делает secret files общедоступными

### Requirement: Exact owned replacement и removal
Runtime SHALL поддерживать protocol-agnostic замену/удаление ожидаемого managed contribution только по уникальному stable owned tag и точному совпадению исходного inbound. Replacement SHALL сохранять тот же tag и позицию, removal SHALL сохранять порядок и значения всех других nodes/settings; foreign drift, duplicate tags и несовпадение expected SHALL давать conflict без mutation. Идентичный replacement или отсутствие удаляемого inbound SHALL быть no-op. Полный candidate validation, fresh snapshot/service/PID guards, защищённое atomic применение, recovery и receipts SHALL сохраняться без protocol logic в runtime; новые operations SHALL иметь отдельные identities для reconciliation.

#### Scenario: Замена или удаление рядом с unmanaged nodes
- **WHEN** ожидаемый inbound точно совпадает со snapshot
- **THEN** runtime меняет только этот owned contribution, сохраняя остальные inbounds/settings и проверяя полный candidate перед применением

#### Scenario: Drift или повтор
- **WHEN** owned node изменён извне, имеет duplicate tag либо desired результат уже присутствует
- **THEN** drift блокирует mutation, а доказанный desired результат не вызывает повторную запись/restart
