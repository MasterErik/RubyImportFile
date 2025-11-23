# README

This README would normally document whatever steps are necessary to get the
application up and running.

Things you may want to cover:

* Создайте файл .env (если его еще нет) в корне вашего проекта и добавьте туда свои настройки

* Создание и Миграция Баз Данных
  rails db:create
  rails db:migrate

* Заливка Данных (Обе Базы)
  rails db:seed            # Для Development
  rails db:seed RAILS_ENV=test # Для Test

* Запуск Тестов
  ruby bin/rails test test/services/velocity_processor_test.rb -v

* Запуск импорта файла import.txt  Если файл находится в другом месте то определите FILE='имя_вашего_файла' 
  rails fund_loads:process

