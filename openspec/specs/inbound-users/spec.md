# inbound-users Specification

## Purpose

Определяет персональный доступ пользователей к принадлежащим серверу managed inbound, безопасное создание и удаление credentials и явный клиентский экспорт.

## Requirements

### Requirement: Пользователи и выбор подключения
Страница сервера SHALL показывать именованных пользователей managed подключений текущего сервера и позволять добавление через форму имени и выбора подключения в стилистике приложения с RU/EN локализацией. Пустые/слишком длинные/control-character имена SHALL отклоняться без mutation; неподдерживаемые, чужие и незавершённые подключения SHALL быть недоступны. Credentials SHALL не отображаться в списке или общем state. Legacy internal credential SHALL сохраняться без автоматического представления как пользователя.

#### Scenario: Добавление пользователя
- **WHEN** пользователь задаёт корректное имя и выбирает поддерживаемое созданное подключение этого сервера
- **THEN** после подтверждения операции и remote результата новый пользователь появляется именно у выбранного подключения

#### Scenario: Legacy и неподдерживаемый тип
- **WHEN** открыта legacy запись либо неподдерживаемый тип
- **THEN** существующие данные сохраняются; internal credential не показывается пользователем, unsupported type недоступен для управления

### Requirement: Подтверждённое управление доступом
Добавление и удаление SHALL использовать текущие verified SSH session, server revision/endpoint/pin и точное совпадение owned inbound. Удаление SHALL требовать подтверждения выбранного пользователя и подключения; обе операции SHALL предупреждать о возможном restart. Только выбранный credential SHALL добавляться/удаляться; остальные credentials, keys, metadata и чужие settings SHALL сохраняться. Full candidate validation, encrypted durable intent, canonical commit после подтверждения, recovery и reconciliation SHALL сохраняться. Pending/unconfirmed операция SHALL блокировать новые mutations; network failure SHALL не выдавать ложный успех. Удаление последнего именованного пользователя SHALL поддерживаться без удаления inbound.

#### Scenario: Удаление отдельного пользователя
- **WHEN** подтверждено удаление пользователя unchanged owned inbound
- **THEN** удаляется только его credential и local metadata после подтверждения config/runtime; другие пользователи и подключения остаются прежними

#### Scenario: Потеря ответа или drift
- **WHEN** ответ потерян после submission либо config/server/session изменились
- **THEN** сохраняются credentials и intent для reconciliation, нет blind retry/overwrite и ложного успеха

#### Scenario: Отмена и lifecycle
- **WHEN** confirmation отменён, выполнена navigation/background или сменился server revision/session
- **THEN** новые mutations не отправляются и старые диалоги не применяют значения к новой session

### Requirement: Персональный экспорт
Явное действие экспорта SHALL выдавать совместимую VLESS + REALITY URI только выбранного подтверждённого пользователя с inbound endpoint и его текущими параметрами. IPv6 и пользовательское название SHALL корректно экранироваться. Export SHALL не включать private key, SSH credentials, чужие UUID или raw server config. Pending операции, неверная принадлежность, stale identity и несовпадающий owned inbound SHALL блокировать экспорт. Ссылка SHALL быть transient в export dialog; clipboard SHALL меняться только по явному действию копирования. Закрытие/navigation/background/stale session SHALL закрывать диалог.

#### Scenario: Экспорт выбранного пользователя
- **WHEN** пользователь явно открывает экспорт подтверждённого пользователя matching owned inbound
- **THEN** получает ссылку с его UUID и public REALITY параметрами, пригодную для импорта совместимым клиентом

#### Scenario: Неподтверждённый или чужой доступ
- **WHEN** имеется pending operation, drift или выбран пользователь другого подключения/сервера
- **THEN** ссылка не выдаётся и clipboard не изменяется
